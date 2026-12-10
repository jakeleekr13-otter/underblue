#!/usr/bin/env python3
"""Puts the Mac store text from docs/MacAppStoreRelease.md into App Store Connect.

Usage:
  scripts/asc_store_text.py --version 1.0.3            # dry run: shows what would change
  scripts/asc_store_text.py --version 1.0.3 --apply    # writes, then reads back and compares
  scripts/asc_store_text.py --version 1.0.3 --apply --build 4   # also attaches build 4

Source of the text:
- Description: "### <language>" under "## Store text (<version>)" in docs/MacAppStoreRelease.md.
- What's New: the "### What's New (<version>)" list in the same file.
- Keywords: the "## Keywords" list in docs/AppStoreMetadata.md (the iPhone ones; English stays as live).
It never submits the version for App Review.
"""
import argparse, os, re, sys

sys.path.insert(0, os.path.expanduser("~/.config/appstoreconnect"))
from asc import request  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLE_ID = "com.underblue.mac"
LANGS = {  # heading in the docs -> App Store Connect locale
    "English (U.S.)": "en-US", "Korean": "ko", "Japanese": "ja",
    "Simplified Chinese": "zh-Hans", "Traditional Chinese": "zh-Hant", "Spanish (Spain)": "es-ES",
}
NOTE_NAMES = {"English": "en-US", "Korean": "ko", "Japanese": "ja", "Simplified Chinese": "zh-Hans",
              "Traditional Chinese": "zh-Hant", "Spanish (Spain)": "es-ES"}


def read(rel):
    with open(os.path.join(REPO, rel), encoding="utf-8") as f:
        return f.read()


def section(text, start, level):
    """Body of the heading line `start`, up to the next heading of the same or a higher level."""
    i = text.index(start + "\n") + len(start) + 1
    stop = re.compile(r"^#{1,%d} " % level, re.M)
    m = stop.search(text, i)
    return text[i:m.start() if m else len(text)].strip("\n")


def load_text(version):
    rel = read("docs/MacAppStoreRelease.md")
    store = section(rel, f"## Store text ({version})", 2)
    out = {loc: {} for loc in LANGS.values()}
    for head, loc in LANGS.items():
        out[loc]["description"] = section(store, f"### {head}", 3).strip()
    for line in section(store, f"### What's New ({version})", 3).splitlines():
        m = re.match(r"- (.+?): (.+)$", line)
        if m and m.group(1) in NOTE_NAMES:
            out[NOTE_NAMES[m.group(1)]]["whatsNew"] = m.group(2).strip()
    meta = read("docs/AppStoreMetadata.md")
    for line in section(meta, "## Keywords", 2).splitlines():
        m = re.match(r"\*\*(.+?):\*\* (\S+)", line)
        if m and m.group(1) in LANGS and LANGS[m.group(1)] != "en-US":
            out[LANGS[m.group(1)]]["keywords"] = m.group(2)
    for loc, fields in out.items():
        assert fields.get("description"), f"no description for {loc}"
        assert fields.get("whatsNew"), f"no What's New for {loc}"
        assert len(fields["description"]) <= 4000, f"{loc} description is {len(fields['description'])} chars"
        if "keywords" in fields:
            assert len(fields["keywords"].encode()) <= 100, f"{loc} keywords are over 100 bytes"
    return out


def ok(status, data, what):
    if not 200 <= status < 300:
        sys.exit(f"{what}: HTTP {status} {data}")
    return data


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", required=True)
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--build", help="build number to attach, for example 4")
    args = ap.parse_args()
    text = load_text(args.version)

    app = ok(*request("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}"), "app")["data"][0]
    app_id, app_name = app["id"], app["attributes"]["name"]
    print("app", app_id, app_name)

    versions = ok(*request("GET", f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=MAC_OS"
                                  f"&filter[versionString]={args.version}"), "versions")["data"]
    if versions:
        vid = versions[0]["id"]
        print("version", args.version, vid, versions[0]["attributes"].get("appStoreState"))
    elif args.apply:
        body = {"data": {"type": "appStoreVersions", "attributes": {"platform": "MAC_OS", "versionString": args.version},
                         "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}}
        vid = ok(*request("POST", "/v1/appStoreVersions", body), "create version")["data"]["id"]
        print("version", args.version, vid, "created")
    else:
        print("version", args.version, "does not exist; --apply creates it")
        vid = None

    # App info: every locale needs a name. The new locales take the English name; subtitle is left as is.
    infos = ok(*request("GET", f"/v1/apps/{app_id}/appInfos"), "appInfos")["data"]
    info = next((i for i in infos if i["attributes"].get("appStoreState") != "READY_FOR_SALE"), infos[0])
    info_locs = {l["attributes"]["locale"]: l for l in
                 ok(*request("GET", f"/v1/appInfos/{info['id']}/appInfoLocalizations"), "appInfo locs")["data"]}
    for loc in text:
        if loc in info_locs:
            continue
        print(f"[{loc}] app info: add, name = {app_name}")
        if args.apply:
            body = {"data": {"type": "appInfoLocalizations", "attributes": {"locale": loc, "name": app_name},
                             "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info["id"]}}}}}
            ok(*request("POST", "/v1/appInfoLocalizations", body), f"{loc} app info")

    existing = {}
    if vid:
        existing = {l["attributes"]["locale"]: l for l in
                    ok(*request("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50"),
                       "version locs")["data"]}
    for loc, fields in text.items():
        cur = existing.get(loc)
        changes = {k: v for k, v in fields.items() if not cur or (cur["attributes"].get(k) or "") != v}
        if not changes:
            print(f"[{loc}] version text: same")
            continue
        print(f"[{loc}] version text: {'update' if cur else 'add'} {sorted(changes)}")
        if not args.apply:
            continue
        if cur:
            body = {"data": {"type": "appStoreVersionLocalizations", "id": cur["id"], "attributes": changes}}
            ok(*request("PATCH", f"/v1/appStoreVersionLocalizations/{cur['id']}", body), f"{loc} update")
        else:
            body = {"data": {"type": "appStoreVersionLocalizations", "attributes": {"locale": loc, **fields},
                             "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}}
            ok(*request("POST", "/v1/appStoreVersionLocalizations", body), f"{loc} add")

    if args.apply and args.build:
        builds = ok(*request("GET", f"/v1/builds?filter[app]={app_id}&filter[version]={args.build}"
                                    f"&filter[preReleaseVersion.version]={args.version}"
                                    f"&filter[preReleaseVersion.platform]=MAC_OS"), "builds")["data"]
        if not builds:
            sys.exit(f"build {args.build} not found (still processing?)")
        b = builds[0]
        print("build", args.build, b["id"], b["attributes"].get("processingState"))
        if b["attributes"].get("processingState") != "VALID":
            sys.exit("build is not VALID yet; run again later")
        ok(*request("PATCH", f"/v1/appStoreVersions/{vid}/relationships/build",
                    {"data": {"type": "builds", "id": b["id"]}}), "attach build")
        print("build attached")

    if args.apply and vid:  # read back and compare every field
        back = {l["attributes"]["locale"]: l["attributes"] for l in
                ok(*request("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50"),
                   "read back")["data"]}
        bad = [(loc, k) for loc, f in text.items() for k, v in f.items() if (back.get(loc, {}).get(k) or "") != v]
        print("read back:", "all fields match" if not bad else f"MISMATCH {bad}")
        return 1 if bad else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
