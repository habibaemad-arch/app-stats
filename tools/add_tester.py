"""One-off: make an internal TestFlight group "Emad" for App Stats and add the account
holder (Emad Abulmagd) to it. Prints no emails (the repo's logs are public)."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "job"))
import fetch  # reuses the App Store Connect token helpers

BUNDLE = "com.emad.appstats"

def j(method, path, **kw):
    r = fetch.asc(method, path, **kw)
    if r.status_code >= 400:
        import re as _re
        print(method, path.split("?")[0], r.status_code, _re.sub(r"[\w.+-]+@[\w-]+\.[\w.]+", "<email>", r.text)[:1500])
        r.raise_for_status()
    return r.json() if r.content else {}

app = j("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE})["data"][0]
groups = fetch.asc_all(f"/v1/apps/{app['id']}/betaGroups")
group = next((g for g in groups if g["attributes"]["name"] == "Emad"), None)
if not group:
    group = j("POST", "/v1/betaGroups", json={"data": {"type": "betaGroups",
        "attributes": {"name": "Emad", "isInternalGroup": True, "hasAccessToAllBuilds": True},
        "relationships": {"app": {"data": {"type": "apps", "id": app["id"]}}}}})["data"]
    print("created internal group Emad")
else:
    print("group Emad exists")

users = fetch.asc_all("/v1/users", {"limit": "200"})
me = [u for u in users if u["attributes"].get("firstName") == "Emad"
      and u["attributes"].get("lastName") == "Abulmagd"]
if len(me) != 1:
    sys.exit(f"expected one user named Emad Abulmagd, found {len(me)}")
email = me[0]["attributes"]["username"]

in_group = fetch.asc_all(f"/v1/betaGroups/{group['id']}/betaTesters")
print("testers already in group:", len(in_group))
print("builds:", len(fetch.asc_all("/v1/builds", {"filter[app]": app["id"]})))
if in_group:
    sys.exit(print("Emad is already in the group") or 0)
testers = j("GET", "/v1/betaTesters", params={"filter[email]": email})["data"]
if testers and False:
    j("POST", f"/v1/betaGroups/{group['id']}/relationships/betaTesters",
      json={"data": [{"type": "betaTesters", "id": testers[0]["id"]}]})
else:
    j("POST", "/v1/betaTesters", json={"data": {"type": "betaTesters",
        "attributes": {"email": email, "firstName": "Emad", "lastName": "Abulmagd"},
        "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group["id"]}]}}}})
print("Emad added to the internal TestFlight group")
print("testers in group now:", len(fetch.asc_all(f"/v1/betaGroups/{group['id']}/betaTesters")))
