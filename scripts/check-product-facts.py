#!/usr/bin/env python3
"""Check that public documents agree with docs/product-facts.json and with the build files.

  scripts/check-product-facts.py            offline checks (CI)
  scripts/check-product-facts.py --online   also checks external links and the latest GitHub release

Exit code: 0 clean, 1 at least one error. Warnings never fail the run: they cover timeouts, rate
limits and pages that refuse robots, which say nothing about whether a link is broken.
Standard library only.
"""
import argparse
import json
import re
import ssl
import sys
import urllib.error
import urllib.request
from pathlib import Path

PUBLIC_DOCS = ["README.md", "CONTRIBUTING.md", "SECURITY.md", "docs/COMPATIBILITY.md",
               "docs/FEATURES.md", "docs/share/INSTALLATION-GUIDE.txt"]

# Wording no document may use, with the reason shown to the writer.
FORBIDDEN = [
    (r"\bany iPad\b", "compatibility is not universal; give the requirement"),
    (r"\bevery (?:iPad|Mac)\b", "compatibility is not universal; give the requirement"),
    (r"\bzero[- ](?:latency|lag)\b", "never measured"),
    (r"\bno (?:latency|lag)\b", "never measured"),
    (r"\bfree forever\b|\bfree (?:and|&) open|\bfree,? open|\bis free\b|\bfor free\b|\bfree software\b|\bgratis\b", "make no statement about price"),
    (r"\bapple silicon (?:m1\+ )?(?:is )?(?:recommended|disarankan)\b", "the release is arm64 only: required, not recommended"),
    (r"\b(?:sidestore|altstore|signrelay|sideload\w*)\b", "retired: the iPad app is on TestFlight"),
    (r"\bOBS Virtual Camera\b", "replaced by the WiredDisplay Camera extension"),
    (r"\b(?:military|bank)[- ]grade\b|\bunhackable\b", "no such evidence"),
]
EVIDENCE_FREE = {"UNSUPPORTED"}


def build_facts(root):
    """Version facts from the files that build the apps. These always win over prose."""
    host = (root / "scripts/build-host-app.sh").read_text()
    ipad = (root / "iPadOSClient/WiredDisplayClient/WiredDisplayClient.xcodeproj/project.pbxproj").read_text()

    def plist(key):
        match = re.search(rf"<key>{key}</key><string>([^<]+)</string>", host)
        return match.group(1) if match else None

    def settings(key):
        return set(re.findall(rf"\b{key} = ([^;]+);", ipad))

    return {"version": plist("CFBundleShortVersionString"), "build": plist("CFBundleVersion"),
            "macos": plist("LSMinimumSystemVersion"), "ipad_versions": settings("MARKETING_VERSION"),
            "ipad_builds": settings("CURRENT_PROJECT_VERSION"), "ipados": settings("IPHONEOS_DEPLOYMENT_TARGET")}


def check_builds(build):
    errors = []
    if build["ipad_versions"] != {build["version"]}:
        errors.append(f"version differs: Mac {build['version']}, iPad {sorted(build['ipad_versions'])}")
    if build["ipad_builds"] != {build["build"]}:
        errors.append(f"build differs: Mac {build['build']}, iPad {sorted(build['ipad_builds'])}")
    if len(build["ipados"]) != 1:
        errors.append(f"iPad project has several deployment targets: {sorted(build['ipados'])}")
    return errors


def check_claims(facts, root):
    errors, seen = [], set()
    for claim in facts["claims"]:
        name = claim.get("id", "?")
        if name in seen:
            errors.append(f"claim {name}: duplicate id")
        seen.add(name)
        if claim.get("status") not in facts["claim_statuses"]:
            errors.append(f"claim {name}: unknown status {claim.get('status')!r}")
        if not claim.get("wording"):
            errors.append(f"claim {name}: no wording")
        if not claim.get("evidence") and claim.get("status") not in EVIDENCE_FREE:
            errors.append(f"claim {name}: no evidence")
        for ref in claim.get("evidence", []):
            if not ref.startswith("http") and not (root / ref).exists():
                errors.append(f"claim {name}: evidence {ref} does not exist")
    return errors


def slug(heading):
    """GitHub's anchor for a heading."""
    text = re.sub(r"<[^>]+>|[`*]", "", heading).strip().lower()
    return re.sub(r"[^\w\- ]", "", text).replace(" ", "-")


def links_in(text):
    """Markdown and HTML link targets, without those inside code."""
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    text = re.sub(r"`[^`\n]*`", "", text)
    found = re.findall(r"\]\(([^)\s]+)\)", text)
    found += re.findall(r"""(?:href|src|srcset)=["']([^"']+)["']""", text)
    return found


def check_document(name, text, facts, build, root):
    errors = []
    for number, line in enumerate(text.splitlines(), 1):
        for pattern, reason in FORBIDDEN:
            hit = re.search(pattern, line, re.I)
            if hit:
                errors.append(f"{name}:{number}: \"{hit.group(0)}\": {reason}")
        for url in re.findall(r"https://testflight\.apple\.com/join/\w+", line):
            if url != facts["links"]["testflight"]:
                errors.append(f"{name}:{number}: TestFlight link {url} is not the one in product-facts.json")
        for found in re.findall(r"WiredDisplay-(\d+\.\d+\.\d+)\.dmg", line):
            if found != build["version"]:
                errors.append(f"{name}:{number}: names DMG {found}, the source is {build['version']}")
    if name.endswith(".md"):
        anchors = {slug(h) for h in re.findall(r"^#{1,6} +(.+)$", text, re.M)}
        for target in links_in(text):
            if target.startswith("#"):
                if target[1:] not in anchors:
                    errors.append(f"{name}: no heading for {target}")
            elif not re.match(r"[a-z]+:", target):
                path = target.split("#")[0]
                if not ((root / name).parent / path).exists():
                    errors.append(f"{name}: missing file {target}")
    return errors


def check_requirements(name, text, build):
    """The README and the guide must state the minimums the apps are built for."""
    errors = []
    mac, ipad = build["macos"].split(".")[0], next(iter(build["ipados"])).split(".")[0]
    if not re.search(rf"macOS {mac}\b", text):
        errors.append(f"{name}: does not state macOS {mac}, the minimum in the Mac app")
    if not re.search(rf"iPadOS {ipad}\b", text):
        errors.append(f"{name}: does not state iPadOS {ipad}, the minimum in the iPad app")
    if not re.search(r"apple silicon", text, re.I):
        errors.append(f"{name}: does not state the Apple silicon requirement")
    return errors


def run_offline(root):
    facts = json.loads((root / "docs/product-facts.json").read_text())
    build = build_facts(root)
    errors = check_builds(build) + check_claims(facts, root)
    for name in PUBLIC_DOCS:
        path = root / name
        if not path.exists():
            errors.append(f"{name}: missing")
            continue
        text = path.read_text()
        errors += check_document(name, text, facts, build, root)
        if name in ("README.md", "docs/share/INSTALLATION-GUIDE.txt"):
            errors += check_requirements(name, text, build)
    return facts, build, errors


def tls_context():
    """Python from python.org ships without root certificates on macOS; use the system bundle then."""
    context = ssl.create_default_context()
    system = Path("/etc/ssl/cert.pem")
    if not context.cert_store_stats()["x509_ca"] and system.exists():
        context.load_verify_locations(system)
    return context


def classify(status):
    """What an HTTP status says about a link: ok, broken, or unknown (the server would not tell)."""
    if 200 <= status < 400:
        return "ok"
    return "broken" if status in (404, 410) else "unknown"


def fetch_status(url):
    if not url.isascii():
        return "broken", "contains a character that must be percent-encoded"
    request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (WiredDisplay link check)"})
    try:
        with urllib.request.urlopen(request, timeout=20, context=tls_context()) as response:
            return classify(response.status), str(response.status)
    except urllib.error.HTTPError as error:
        return classify(error.code), str(error.code)
    except (urllib.error.URLError, TimeoutError, OSError) as error:
        return "unknown", str(error)


def fetch_latest_release():
    """The latest public release tag without its "v". Injected in tests (CR-040)."""
    api = "https://api.github.com/repos/sibawono/WiredDisplay/releases/latest"
    with urllib.request.urlopen(api, timeout=20, context=tls_context()) as response:
        return json.load(response)["tag_name"].lstrip("v")


def run_online(root, facts, build, fetch=fetch_status, latest_release=None):
    errors, warnings, reached = [], [], 0
    urls = set(facts["links"].values())
    for name in PUBLIC_DOCS:
        if (root / name).exists():
            urls |= {u.split("#")[0] for u in links_in((root / name).read_text()) if u.startswith("http")}
    for url in sorted(urls):
        verdict, detail = fetch(url)
        reached += verdict != "unknown"
        if verdict == "broken":
            errors.append(f"broken link ({detail}): {url}")
        elif verdict == "unknown":
            warnings.append(f"could not check ({detail}): {url}")
    if not reached:
        errors.append("no link could be checked: no network, or no root certificates")
    try:
        tag = (latest_release or fetch_latest_release)()
        if tag != build["version"]:
            warnings.append(f"latest release is {tag}, the source is {build['version']} (normal between releases)")
    except (urllib.error.URLError, TimeoutError, OSError, KeyError, ValueError) as error:
        warnings.append(f"could not read the latest release: {error}")
    return errors, warnings


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--online", action="store_true", help="also check external links and the latest release")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    args = parser.parse_args()
    facts, build, errors = run_offline(args.root)
    warnings = []
    if args.online:
        more, warnings = run_online(args.root, facts, build)
        errors += more
    for warning in warnings:
        print(f"warning: {warning}")
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    print(f"product facts: source {build['version']} (build {build['build']}), "
          f"{len(facts['claims'])} claims, {len(errors)} errors, {len(warnings)} warnings")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
