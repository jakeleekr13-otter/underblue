#!/usr/bin/env python3
"""Puts store text into App Store Connect.

Mac (default): the full store text from docs/MacAppStoreRelease.md (see below).
iPhone (--platform ios): only What's New, from "## What's New (<version>)" in docs/AppStoreMetadata.md.
A new version copies the other fields from the live one.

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
PLATFORMS = {"mac": ("com.underblue.mac", "MAC_OS"), "ios": ("com.underblue.app", "IOS")}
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
    for line in section(store, "### Promotional text", 3).splitlines():
        m = re.match(r"- (.+?): (.+)$", line)
        if m and m.group(1) in NOTE_NAMES:
            out[NOTE_NAMES[m.group(1)]]["promotionalText"] = m.group(2).strip()
            assert len(m.group(2).strip()) <= 170, f"{m.group(1)} promotional text is over 170 characters"
    for line in section(store, "### Marketing URL", 3).splitlines():
        m = re.match(r"- (.+?): (https://\S+)$", line)
        if m and m.group(1) in NOTE_NAMES:
            out[NOTE_NAMES[m.group(1)]]["marketingUrl"] = m.group(2)
    subtitles = {}
    for line in section(store, "### Subtitle", 3).splitlines():
        m = re.match(r"- (.+?): (.+)$", line)
        if m and m.group(1) in NOTE_NAMES:
            subtitles[NOTE_NAMES[m.group(1)]] = m.group(2).strip()
            assert len(subtitles[NOTE_NAMES[m.group(1)]]) <= 30, f"{m.group(1)} subtitle is over 30 characters"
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
    return out, subtitles


def load_ios_notes(version):
    meta = read("docs/AppStoreMetadata.md")
    out = {}
    for line in section(meta, f"## What's New ({version})", 2).splitlines():
        m = re.match(r"\*\*(.+?):\*\* (.+)$", line)
        if m and m.group(1) in NOTE_NAMES:
            out[NOTE_NAMES[m.group(1)]] = {"whatsNew": m.group(2).strip()}
    assert set(out) == set(NOTE_NAMES.values()), f"What's New ({version}) lacks {set(NOTE_NAMES.values()) - set(out)}"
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
    ap.add_argument("--platform", choices=sorted(PLATFORMS), default="mac")
    args = ap.parse_args()
    bundle_id, platform = PLATFORMS[args.platform]
    if args.platform == "ios":
        text, subtitles = load_ios_notes(args.version), {}
    else:
        text, subtitles = load_text(args.version)

    app = ok(*request("GET", f"/v1/apps?filter[bundleId]={bundle_id}"), "app")["data"][0]
    app_id, app_name = app["id"], app["attributes"]["name"]
    print("app", app_id, app_name)

    versions = ok(*request("GET", f"/v1/apps/{app_id}/appStoreVersions?filter[platform]={platform}"
                                  f"&filter[versionString]={args.version}"), "versions")["data"]
    if versions:
        vid = versions[0]["id"]
        print("version", args.version, vid, versions[0]["attributes"].get("appStoreState"))
    elif args.apply:
        body = {"data": {"type": "appStoreVersions", "attributes": {"platform": platform, "versionString": args.version},
                         "relationships": {"app": {"data": {"type": "apps", "id": app_id}}}}}
        vid = ok(*request("POST", "/v1/appStoreVersions", body), "create version")["data"]["id"]
        print("version", args.version, vid, "created")
    else:
        print("version", args.version, "does not exist; --apply creates it")
        vid = None

    # App info: every locale needs a name. The new locales take the English name; subtitle is left as is.
    infos = ok(*request("GET", f"/v1/apps/{app_id}/appInfos"), "appInfos")["data"]
    live = {"READY_FOR_SALE", "READY_FOR_DISTRIBUTION"}
    editable = [i for i in infos if i["attributes"].get("state") not in live
                and i["attributes"].get("appStoreState") not in live]
    if not editable and args.apply:
        sys.exit("no editable app info (it appears once the new version exists)")
    info = editable[0] if editable else infos[0]
    info_locs = {l["attributes"]["locale"]: l for l in
                 ok(*request("GET", f"/v1/appInfos/{info['id']}/appInfoLocalizations"), "appInfo locs")["data"]}
    privacy = (info_locs.get("en-US") or {}).get("attributes", {}).get("privacyPolicyUrl")
    for loc in (text if args.platform == "mac" else []):
        want = {"privacyPolicyUrl": privacy} if privacy else {}
        if loc in subtitles:
            want["subtitle"] = subtitles[loc]
        cur = info_locs.get(loc)
        if not cur:
            print(f"[{loc}] app info: add, name = {app_name}, {sorted(want)}")
            if args.apply:
                body = {"data": {"type": "appInfoLocalizations", "attributes": {"locale": loc, "name": app_name, **want},
                                 "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info["id"]}}}}}
                ok(*request("POST", "/v1/appInfoLocalizations", body), f"{loc} app info")
            continue
        changes = {k: v for k, v in want.items() if (cur["attributes"].get(k) or "") != v}
        print(f"[{loc}] app info: " + (f"update {sorted(changes)}" if changes else "same"))
        if args.apply and changes:
            body = {"data": {"type": "appInfoLocalizations", "id": cur["id"], "attributes": changes}}
            ok(*request("PATCH", f"/v1/appInfoLocalizations/{cur['id']}", body), f"{loc} app info update")

    existing = {}
    if vid:
        existing = {l["attributes"]["locale"]: l for l in
                    ok(*request("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=50"),
                       "version locs")["data"]}
    support = (existing.get("en-US") or {}).get("attributes", {}).get("supportUrl")
    for loc, fields in text.items():
        if support and args.platform == "mac":
            fields["supportUrl"] = support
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
                                    f"&filter[preReleaseVersion.platform]={platform}"), "builds")["data"]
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
