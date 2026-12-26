"""Collects app stats and writes ONE encrypted file: site/stats.json.

Runs on GitHub Actions (see .github/workflows/stats.yml). Every key comes from an
environment variable that the workflow fills from the repository's secrets, so
nothing private is stored in this code. A source whose secrets are not set yet is
skipped and reported in the file's "errors" list.

Sources
  apple   App Store Connect API: first-time downloads (Sales and Trends) and active
          devices (Analytics Reports, "App Sessions" report).
  play    Google Play installs reports in the Play Console Cloud Storage bucket.
  admob   AdMob API network report: estimated earnings and impressions per app.

The file is encrypted with AES-256-GCM; the key comes from STATS_PASSPHRASE via
PBKDF2-SHA256. Only the iPhone app, with the same passphrase, can read it.
"""
import base64, csv, datetime as dt, gzip, io, json, os, sys, time, traceback

import jwt, requests
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC

DAYS = int(os.environ.get("STATS_DAYS", "35"))
TODAY = dt.datetime.now(dt.timezone.utc).date()
START = TODAY - dt.timedelta(days=DAYS)
ASC = "https://api.appstoreconnect.apple.com"
S = requests.Session()
S.headers["User-Agent"] = "app-stats-job"

rows = []      # {"d": "YYYY-MM-DD", "src": "apple|play|admob", "app": name, "id": id, ...metrics}
errors = {}
notes = []
play_files = []
totals = {}   # {"admob": [{"id","app","earnings","impressions","since"}]} all-time


def env(name):
    v = os.environ.get(name, "").strip()
    return v or None


def add(day, src, app, app_id, **metrics):
    rows.append({"d": day, "src": src, "app": app, "id": str(app_id), **metrics})


# ---------------------------------------------------------------- Apple
def asc_token():
    key = env("ASC_KEY_P8").replace("\\n", "\n")
    now = int(time.time())
    return jwt.encode(
        {"iss": env("ASC_ISSUER_ID"), "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
        key, algorithm="ES256", headers={"kid": env("ASC_KEY_ID"), "typ": "JWT"})


def asc(method, path, **kw):
    url = path if path.startswith("http") else ASC + path
    r = S.request(method, url, headers={"Authorization": "Bearer " + asc_token()}, timeout=60, **kw)
    return r


def asc_json(path, **kw):
    r = asc("GET", path, **kw)
    r.raise_for_status()
    return r.json()


def asc_all(path, params=None):
    out, url = [], path
    while url:
        j = asc_json(url, params=params)
        params = None
        out += j.get("data", [])
        url = j.get("links", {}).get("next")
    return out


FIRST_DOWNLOAD_TYPES = {"1", "1F", "1T", "F1", "1E", "1EP", "1EU"}


def apple_downloads(apps):
    vendor = env("ASC_VENDOR_NUMBER")
    if not vendor:
        raise RuntimeError("ASC_VENDOR_NUMBER secret not set")
    names = {a["id"]: a["attributes"]["name"] for a in apps}
    day = START
    while day < TODAY:
        r = asc("GET", "/v1/salesReports", params={
            "filter[frequency]": "DAILY", "filter[reportType]": "SALES",
            "filter[reportSubType]": "SUMMARY", "filter[vendorNumber]": vendor,
            "filter[reportDate]": day.isoformat(), "filter[version]": "1_0"})
        if r.status_code == 200:
            text = gzip.decompress(r.content).decode("utf-8")
            per_app = {}
            for rec in csv.DictReader(io.StringIO(text), delimiter="\t"):
                if rec.get("Product Type Identifier", "").strip() not in FIRST_DOWNLOAD_TYPES:
                    continue
                aid = rec.get("Apple Identifier", "").strip()
                per_app.setdefault(aid, [rec.get("Title", aid), 0])
                per_app[aid][1] += int(float(rec.get("Units", "0") or 0))
            for aid, (title, units) in per_app.items():
                add(day.isoformat(), "apple", names.get(aid, title), aid, downloads=units)
        elif r.status_code != 404:   # 404 = no sales that day, or not ready yet
            notes.append(f"apple sales {day}: HTTP {r.status_code}")
        day += dt.timedelta(days=1)


def apple_active(apps):
    """Active devices from the 'App Sessions' Analytics report (one ONGOING request per app)."""
    for a in apps:
        aid, name = a["id"], a["attributes"]["name"]
        reqs = asc_all(f"/v1/apps/{aid}/analyticsReportRequests")
        req = next((q for q in reqs if q["attributes"].get("accessType") == "ONGOING"
                    and not q["attributes"].get("stoppedDueToInactivity")), None)
        if not req:
            body = {"data": {"type": "analyticsReportRequests",
                             "attributes": {"accessType": "ONGOING"},
                             "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}}
            r = asc("POST", "/v1/analyticsReportRequests", json=body)
            notes.append(f"apple analytics requested for {name}: HTTP {r.status_code} (data appears in 1-2 days)")
            continue
        reports = asc_all(f"/v1/analyticsReportRequests/{req['id']}/reports",
                          {"filter[category]": "APP_USAGE"})
        rep = next((x for x in reports if "session" in x["attributes"]["name"].lower()
                    and "standard" in x["attributes"]["name"].lower()), None)
        if not rep:
            notes.append(f"apple analytics: no sessions report yet for {name}")
            continue
        insts = asc_all(f"/v1/analyticsReports/{rep['id']}/instances",
                        {"filter[granularity]": "DAILY", "limit": "200"})
        per_day = {}
        for inst in insts:
            pdate = inst["attributes"].get("processingDate", "")
            if not pdate or pdate < START.isoformat():
                continue
            for seg in asc_all(f"/v1/analyticsReportInstances/{inst['id']}/segments"):
                raw = S.get(seg["attributes"]["url"], timeout=120).content
                try:
                    raw = gzip.decompress(raw)
                except OSError:
                    pass
                for rec in csv.DictReader(io.StringIO(raw.decode("utf-8")), delimiter="\t"):
                    d = rec.get("Date", "")[:10]
                    n = rec.get("Unique Devices") or rec.get("Unique devices") or "0"
                    if d >= START.isoformat():
                        per_day[d] = per_day.get(d, 0) + int(float(n or 0))
        for d, n in per_day.items():
            add(d, "apple", name, aid, active=n)


def apple():
    for v in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_P8"):
        if not env(v):
            raise RuntimeError(f"{v} secret not set")
    apps = asc_all("/v1/apps", {"fields[apps]": "name,bundleId", "limit": "200"})
    try:
        apple_downloads(apps)
    except Exception as e:
        errors["apple downloads"] = short(e)
    try:
        apple_active(apps)
    except Exception as e:
        errors["apple active"] = short(e)


# ---------------------------------------------------------------- Google Play
def play():
    from google.cloud import storage
    bucket_name = env("PLAY_BUCKET")
    if not bucket_name:
        raise RuntimeError("PLAY_BUCKET secret not set")
    bucket_name = bucket_name.replace("gs://", "").split("/")[0]
    info = json.loads(env("PLAY_SERVICE_ACCOUNT_JSON") or "null")
    if info:   # a JSON key, if one was given
        from google.oauth2 import service_account
        creds = service_account.Credentials.from_service_account_info(
            info, scopes=["https://www.googleapis.com/auth/devstorage.read_only"])
        client = storage.Client(project=info.get("project_id"), credentials=creds)
    else:      # keyless: GitHub's sign-in, set up by google-github-actions/auth in the workflow
        import google.auth
        creds, project = google.auth.default(scopes=["https://www.googleapis.com/auth/devstorage.read_only"])
        client = storage.Client(project=project or "app-stats-518116", credentials=creds)
    months = {START.strftime("%Y%m"), TODAY.strftime("%Y%m")}
    names = {
        "com.tafseer.ahlam": "تفسير الأحلام",
        "com.hijri.calendar.android": "التقويم الهجري",
        "com.ramadan.library": "مكتبة رمضان",
        "tajweed.hafs": "علم التجويد",
        "tajweed.warsh": "علم التجويد (ورش)",
        "com.manasek.omrah": "صفة العمرة",
        "com.emsakeya.app": "إمساكية رمضان 2027-1448",
    }
    names.update(json.loads(env("PLAY_APP_NAMES") or "{}"))
    headers_logged = []
    for blob in client.list_blobs(bucket_name, prefix="stats/installs/"):
        n = blob.name
        if not n.endswith("_overview.csv") or not any(f"_{m}_" in n for m in months):
            continue
        if f"_{TODAY.strftime('%Y%m')}_" in n:
            play_files.append(n.rsplit("/", 1)[-1])
        text = blob.download_as_bytes().decode("utf-16").lstrip("\ufeff")
        # File names look like stats/installs/installs_<package>_<YYYYMM>_overview.csv
        base = n.rsplit("/", 1)[-1]
        file_pkg = base[len("installs_"):].rsplit("_", 2)[0] if base.startswith("installs_") else ""
        reader = csv.DictReader(io.StringIO(text))
        if reader.fieldnames and not headers_logged:
            print(f"play csv columns: {[h.strip() for h in reader.fieldnames]}")
            headers_logged.append(1)
        for raw in reader:
            rec = {(k or "").strip().lower(): (v or "") for k, v in raw.items()}
            d = rec.get("date", "")
            pkg = rec.get("package name", "").strip() or file_pkg
            if d < START.isoformat():
                continue
            def num(*cols):
                for c in cols:
                    c = c.lower()
                    if rec.get(c, "").strip():
                        return int(float(rec[c]))
                return None
            m = {"downloads": num("Daily User Installs", "Install events", "Daily Device Installs")}
            act = num("Active Device Installs")
            if act is not None:
                m["active"] = act
            add(d, "play", names.get(pkg, pkg), pkg, **m)


# ---------------------------------------------------------------- AdMob
def admob():
    cid, secret, refresh = env("ADMOB_CLIENT_ID"), env("ADMOB_CLIENT_SECRET"), env("ADMOB_REFRESH_TOKEN")
    if secret and secret.lstrip().startswith("{"):
        # The whole downloaded client JSON was pasted: take the fields from it.
        blob = json.loads(secret)
        blob = blob.get("web") or blob.get("installed") or blob
        secret = blob.get("client_secret", "")
        cid = cid or blob.get("client_id", "")
    pub = env("ADMOB_PUBLISHER_ID") or "pub-7294635817569236"
    if not (cid and secret and refresh):
        raise RuntimeError("ADMOB_CLIENT_ID / ADMOB_CLIENT_SECRET / ADMOB_REFRESH_TOKEN secrets not set")
    tok = S.post("https://oauth2.googleapis.com/token", data={
        "client_id": cid, "client_secret": secret, "refresh_token": refresh,
        "grant_type": "refresh_token"}, timeout=60)
    tok.raise_for_status()
    access = tok.json()["access_token"]
    def ymd(x):
        return {"year": x.year, "month": x.month, "day": x.day}
    body = {"reportSpec": {
        "dateRange": {"startDate": ymd(START), "endDate": ymd(TODAY)},
        "dimensions": ["DATE", "APP"],
        "metrics": ["ESTIMATED_EARNINGS", "IMPRESSIONS"],
        "localizationSettings": {"currencyCode": "USD"}}}
    url = f"https://admob.googleapis.com/v1/accounts/{pub}/networkReport:generate"
    auth = {"Authorization": "Bearer " + access}
    r = S.post(url, headers=auth, json=body, timeout=120)
    r.raise_for_status()
    admob_totals(url, auth, ymd)
    for part in r.json():
        row = part.get("row")
        if not row:
            continue
        dv, mv = row["dimensionValues"], row["metricValues"]
        d = dv["DATE"]["value"]
        d = f"{d[:4]}-{d[4:6]}-{d[6:]}"
        app = dv["APP"]
        add(d, "admob", app.get("displayLabel", app["value"]), app["value"],
            earnings=round(int(mv.get("ESTIMATED_EARNINGS", {}).get("microsValue", 0)) / 1e6, 4),
            impressions=int(mv.get("IMPRESSIONS", {}).get("integerValue", 0)))


def admob_totals(url, auth, ymd):
    """Earnings per app since the account began, one request per calendar year."""
    acc = {}
    first = int(env("ADMOB_FIRST_YEAR") or "2012")
    for year in range(first, TODAY.year + 1):
        start = dt.date(year, 1, 1)
        end = min(dt.date(year, 12, 31), TODAY)
        body = {"reportSpec": {
            "dateRange": {"startDate": ymd(start), "endDate": ymd(end)},
            "dimensions": ["APP"],
            "metrics": ["ESTIMATED_EARNINGS", "IMPRESSIONS"],
            "localizationSettings": {"currencyCode": "USD"}}}
        r = S.post(url, headers=auth, json=body, timeout=120)
        r.raise_for_status()
        for part in r.json():
            row = part.get("row")
            if not row:
                continue
            app = row["dimensionValues"]["APP"]
            mv = row["metricValues"]
            e = acc.setdefault(app["value"], {"id": app["value"],
                                              "app": app.get("displayLabel", app["value"]),
                                              "earnings": 0.0, "impressions": 0, "since": start.isoformat()})
            e["earnings"] += int(mv.get("ESTIMATED_EARNINGS", {}).get("microsValue", 0)) / 1e6
            e["impressions"] += int(mv.get("IMPRESSIONS", {}).get("integerValue", 0))
    for e in acc.values():
        e["earnings"] = round(e["earnings"], 2)
    totals["admob"] = sorted(acc.values(), key=lambda e: -e["earnings"])


# ---------------------------------------------------------------- output
def short(e):
    msg = f"{type(e).__name__}: {e}"
    return msg[:300]


def friendly(name, e):
    """A plain-words message for the app; the full error stays in the job log."""
    text = f"{type(e).__name__}: {e}"
    if name == "play" and ("403" in text or "Forbidden" in text):
        return "Waiting for Google Play to give the reports robot access (can take up to a day)."
    if "secrets not set" in text or "not set" in text:
        return "Not set up yet."
    if any(k in text for k in ("invalid_grant", "401", "Unauthorized")):
        return "Sign-in expired. The access needs to be renewed."
    if any(k in text for k in ("Timeout", "ConnectionError", "503", "500")):
        return "The service didn't answer this time. It will retry on the next run."
    return "Couldn't fetch this time. It will retry on the next run."


def encrypt(obj, passphrase):
    salt, nonce = os.urandom(16), os.urandom(12)
    iters = 210_000
    key = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt, iterations=iters).derive(passphrase.encode())
    ct = AESGCM(key).encrypt(nonce, json.dumps(obj, separators=(",", ":")).encode(), None)
    b64 = lambda b: base64.b64encode(b).decode()
    return {"v": 1, "kdf": "pbkdf2-sha256", "iter": iters, "salt": b64(salt), "box": b64(nonce + ct)}


def main():
    passphrase = env("STATS_PASSPHRASE")
    if not passphrase or len(passphrase) < 12:
        sys.exit("STATS_PASSPHRASE secret missing or shorter than 12 characters")
    for name, fn in (("apple", apple), ("play", play), ("admob", admob)):
        try:
            fn()
        except Exception as e:
            traceback.print_exc()
            print(f"error {name}: {short(e)}")
            errors[name] = friendly(name, e)
    data = {"generated": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
            "currency": "USD", "errors": errors, "notes": notes, "rows": rows, "totals": totals}
    # The log is public for a public repo: print counts only, never the figures.
    by_src = {}
    for r in rows:
        by_src[r["src"]] = by_src.get(r["src"], 0) + 1
    print(f"rows per source: {by_src}")
    print(f"play apps: {sorted({r['id'] for r in rows if r['src'] == 'play'})}")
    print(f"play report files this month: {sorted(play_files)}")
    print(f"all-time apps: { {k: len(v) for k, v in totals.items()} }")
    for n in notes:
        print(f"note: {n}")
    os.makedirs("site", exist_ok=True)
    with open("site/stats.json", "w") as f:
        json.dump(encrypt(data, passphrase), f)
    with open("site/index.html", "w") as f:
        f.write("<!doctype html><meta charset=utf-8><title>App Stats</title>"
                "<h1>App Stats</h1><p>A private dashboard app used only by its developer. "
                "It reads the developer's own App Store Connect, Google Play and AdMob reports with "
                "read-only access, and publishes them here encrypted. It collects no data about "
                "anyone else and shares nothing with third parties.</p>")


if __name__ == "__main__":
    main()
