#!/usr/bin/env python3
"""Check outgoing Git history and the exact signed bytes of a release DMG."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile


VERSION = "8.30.1"
TOOL_DIGESTS = {
    "darwin_arm64": "b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5",
    "darwin_x64": "dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709",
    "linux_x64": "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb",
}
MAX_FILE = 256 * 1024 * 1024
HOME_PATH = re.compile(
    r"(?i)(?:/(?:Users|home)/|[A-Z]:[\\/]+Users[\\/]+)([A-Za-z0-9_.+-]{1,80})"
    r"(?=[\\/\s\"'<>,:\]]|$)"
)
MACHINE_TEMP = re.compile(r"(?i)/(?:private/)?var/folders/[a-z0-9]{2}/[a-z0-9_]{14,}/")
EMAIL = re.compile(r"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,24}\b")
OID = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
FIXTURE_ROOTS = {"user", "username", "example", "yourname", "your-user-name", "test", "shared", "runner", "..."}
LICENSE_EMAIL = "326d99a5a07ba177fe1943fdded70bf24c449090ed2346ec34913a2f5a68795b"
INITIAL_BASELINES = {
    "bd491d39a8dd7571198e52f5c8b35a62342011f7",  # NotchGauge main after history cleanup.
    "8fa136d42afe83cfe86488909f064aba4e23bdbd",  # Mirage Unpacker main after history cleanup.
}
BINARY_EMAIL_MATCHES = {
    "Resources/QuotaView-0.3.5-Overview.png": (
        "4402b0015cc1d50dfd64fe62f6701b58d6ce93b780b5c47fb74e3510e64846de",
        "8b5741c08ad799d544a1a67f984d9a693e26f4792033ac5917eb502e5c4e949a",
    ),
    "docs/media/readme/en/01-tasks.jpg": (
        "4d9383f62f316d80bb58b467024ca40ff1e4fc0d94515a18385fc68cebc7f8e2",
        "52359612a1d72954d7fe62394f365aaeb0ad63c13095cba0844b66df44536450",
    ),
}
ASTASANS_EMAIL_MATCH = "ebbe5825373109abc85a5432bba4963178bc826cf091329054c3a57df92675e5"

# Fingerprint exact confirmed false positives, scoped to the original path and
# detector rule. Changes to fixture contents must pass review again.
SAFE_MATCHES = {
    ("Sources/QuotaView/App/AppUpdateController.swift", "generic-api-key"): {
        "6600adfd7b62e8b5db50041f5f3a6371fa0d8b1385fba745f20b2ec494db0494",
    },  # Public Sparkle verification key.
    ("Tests/QuotaViewCoreTests/NativeAgentRuntimeSmokeTests.swift", "generic-api-key"): {
        "9face06f0e9936612e014beeea1666841d92344a799d74f7008e28367d16f808",
        "6d5592fb74ecaa490e86d622f583c9de38f1e544d17fa2b79b9ec7d221e3d4db",
        "4d14479014c454b0b2dc2842900b16768b821a5b2a67171a903c2ad364fb08e1",
    },  # Synthetic Cursor inputs.
    ("tools/testdata/baseline-scene.expected.json", "jfrog-identity-token"): {
        "075354002ecf44787bf1c4ec8a5c45f8043d493bedf247d76b21f2ad7ce9e508",
        "0b154c1bda0acdc1e5843a0107242b30fff1cd3cbb54ebbf4b2b2d0482973ecd",
        "d027e88de8fc93d3ca513e5a26b10c5d590b434c1bdb58acc055d988be999076",
    },  # SHA-256 baselines for fixture assets.
    ("NotchGauge.app/Contents/Frameworks/NotchGaugeCore.framework/Versions/A/NotchGaugeCore", "generic-api-key"): {
        "9f9f5111f7b27a781f1f1ddde5ebc2dd2b796bfc7365c9c28b548e564176929f",
    },  # Hex character table used to validate digests.
}


class GuardError(Exception):
    pass


def run(args, *, allow=(0,), cwd=None):
    try:
        result = subprocess.run(args, cwd=cwd, capture_output=True, check=False)
    except OSError:
        raise GuardError(f"Unable to start {Path(args[0]).name}") from None
    if result.returncode not in allow:
        raise GuardError(f"{Path(args[0]).name} exited with status {result.returncode}")
    return result


def git(*args):
    return run(["git", *args]).stdout


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def file_sha256(path):
    with path.open("rb") as source:
        checksum = hashlib.sha256()
        for block in iter(lambda: source.read(1024 * 1024), b""):
            checksum.update(block)
        return checksum.hexdigest()


def installed_path():
    common = Path(os.fsdecode(git("rev-parse", "--git-common-dir").strip())).resolve()
    return common / "privacy" / "gitleaks"


def require_tool():
    path = Path(os.environ["GITLEAKS_BIN"]).resolve() if "GITLEAKS_BIN" in os.environ else installed_path()
    if not path.is_file():
        raise GuardError("Run python3 scripts/privacy/guard.py install-tool first")
    if run([str(path), "version"]).stdout.decode().strip().lstrip("v") != VERSION:
        raise GuardError("The installed Gitleaks version does not match the pinned version")
    return path


def install_tool():
    if "GITLEAKS_BIN" in os.environ or installed_path().is_file():
        require_tool()
        return
    arch = {"aarch64": "arm64", "arm64": "arm64", "x86_64": "x64", "AMD64": "x64"}.get(platform.machine())
    key = f"{platform.system().lower()}_{arch}"
    if key not in TOOL_DIGESTS:
        raise GuardError("No pinned Gitleaks release asset is configured for this platform")
    asset = f"gitleaks_{VERSION}_{key}.tar.gz"
    url = f"https://github.com/gitleaks/gitleaks/releases/download/v{VERSION}/{asset}"
    with urllib.request.urlopen(url, timeout=90) as response:
        data = bounded_read(response)
    if sha256(data) != TOOL_DIGESTS[key]:
        raise GuardError("Gitleaks release download failed SHA-256 verification")
    install = installed_path()
    install.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=install.parent) as directory:
        temporary = Path(directory) / "gitleaks"
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
            member = next((m for m in archive if m.name == "gitleaks" and m.isfile()), None)
            if member is None:
                raise GuardError("The verified Gitleaks archive lacks its executable")
            with archive.extractfile(member) as executable:
                temporary.write_bytes(bounded_read(executable))
        temporary.chmod(0o755)
        temporary.replace(install)
    require_tool()


def setup():
    current = run(["git", "config", "--get", "core.hooksPath"], allow=(0, 1)).stdout.decode().strip()
    if current and current != ".githooks":
        raise GuardError("An existing core.hooksPath is configured. Integrate the versioned pre-push hook there")
    default_hook = Path(os.fsdecode(git("rev-parse", "--git-path", "hooks/pre-push").strip()))
    if not current and default_hook.is_file():
        raise GuardError("An existing pre-push hook is configured. Integrate the privacy check there")
    hook = Path(os.fsdecode(git("rev-parse", "--show-toplevel").strip())) / ".githooks" / "pre-push"
    if not os.access(hook, os.X_OK):
        raise GuardError("The versioned pre-push hook is missing or not executable")
    install_tool()
    git("config", "--local", "core.hooksPath", ".githooks")
    print("Versioned privacy pre-push check installed")


def alias(email):
    address = email.lower()
    return address == "noreply@github.com" or address.endswith("@users.noreply.github.com")


def example_email(email):
    domain = email.rsplit("@", 1)[-1].lower()
    return domain in {"example.com", "example.net", "example.org"} or domain.endswith(
        (".example", ".invalid", ".test", ".localhost")
    ) or bool(re.fullmatch(r"[1-4]x\.(png|jpe?g|pdf|webp|icns)", domain))


def public_license(email, name):
    if not (name in {"LICENSES/Sparkle.txt", "third-party-licenses/Sparkle-LICENSE.txt"}
            or name.lower().endswith("/contents/resources/sparkle-license.txt")):
        return False
    return sha256(email.lower().encode()) == LICENSE_EMAIL


def known_binary_email_match(email, name, blob_hash):
    # Compressed media bytes and an unchanged vendor font contain strings
    # resembling addresses. Exceptions are scoped to their reviewed bytes.
    if blob_hash is None:
        return False
    email_hash = sha256(email.encode())
    if BINARY_EMAIL_MATCHES.get(name) == (blob_hash, email_hash):
        return True
    return (name.endswith("/Fonts/AstaSans-Regular.ttf")
            and blob_hash == "c5585d2f702b91fccb7887c5e2a653fe2e9169ab7c74a4a901b38ff88cee2f27"
            and email_hash == ASTASANS_EMAIL_MATCH)


def home_match(text, match, name):
    account = match.group(1).lower()
    fixture = (
        name == "Tests/QuotaViewCoreTests/DevinSessionUsageTests.swift" and account == ".local"
    ) or (
        name in {"app/Sources/PKDKit/Storage/StorageSafety.swift", "tools/testdata/evidence_tool_safety.py"}
        and account in {"xxx", "foo"}
    )
    return not fixture and account not in FIXTURE_ROOTS


def safe_name(name):
    redacted = EMAIL.sub("<email>", HOME_PATH.sub("<home>", MACHINE_TEMP.sub("<temporary>", name)))
    return re.sub(r"[\x00-\x1f\x7f]", "?", redacted)[:260]


def bounded_read(source):
    result = source.read(MAX_FILE + 1)
    if len(result) > MAX_FILE:
        raise GuardError("A file exceeds the privacy scanner's 256 MiB safety limit")
    return result


def string_view(data):
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        return data.decode("utf-16", "replace")
    if b"\0" not in data:
        try:
            return data.decode("utf-8")
        except UnicodeDecodeError:
            pass
    # Keep printable data from Mach-O, binary plists, and compiled resources.
    views = [x.group().decode("ascii") for x in re.finditer(rb"[\x20-\x7e]{6,}", data)]
    for pattern, encoding in ((rb"(?:[\x20-\x7e]\x00){7,}", "utf-16-le"),
                              (rb"(?:\x00[\x20-\x7e]){7,}", "utf-16-be")):
        views.extend(x.group().decode(encoding) for x in re.finditer(pattern, data))
    return "\n".join(views)


class Scan:
    def __init__(self, temporary):
        self.root = Path(temporary)
        self.corpus = self.root / "corpus"
        self.corpus.mkdir()
        self.names = {}
        self.findings = set()
        self.files = 0

    def add(self, name, text, blob_hash=None):
        if any(home_match(text, m, name) for m in HOME_PATH.finditer(text)) or MACHINE_TEMP.search(text):
            self.findings.add(("machine-specific absolute path", safe_name(name)))
        if any(not (alias(e) or example_email(e) or public_license(e, name)
                    or known_binary_email_match(e, name, blob_hash)) for e in EMAIL.findall(text)):
            self.findings.add(("non-public email format", safe_name(name)))
        if text.strip():
            item = f"{len(self.names)+1:06d}.txt"
            self.names[item] = name
            (self.corpus / item).write_text(text, encoding="utf-8")

    def scan(self, name, data, depth=0):
        self.files += 1
        self.add(name, name)
        if zipfile.is_zipfile(io.BytesIO(data)):
            if depth >= 3:
                raise GuardError("Nested archive exceeds the privacy scanner's safety limit")
            with zipfile.ZipFile(io.BytesIO(data)) as bundle:
                for info in bundle.infolist():
                    if not info.is_dir():
                        with bundle.open(info) as contents:
                            self.scan(f"{name}!{info.filename}", bounded_read(contents), depth+1)
        elif name.lower().endswith((".tar", ".tar.gz", ".tgz", ".tar.xz", ".tar.bz2")):
            if depth >= 3:
                raise GuardError("Nested archive exceeds the privacy scanner's safety limit")
            with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as bundle:
                for member in bundle:
                    label = f"{name}!{member.name}"
                    if member.isfile():
                        with bundle.extractfile(member) as contents:
                            self.scan(label, bounded_read(contents), depth+1)
                    elif member.issym() or member.islnk():
                        self.add(label, member.linkname)
        else:
            self.add(name, string_view(data), sha256(data))

    def identity(self, label, lines):
        headers, _, message = lines.partition(b"\n\n")
        addresses = re.findall(rb"(?m)^(?:author|committer|tagger) .*<([^<>\r\n]+)> ", headers)
        if not addresses or any(not alias(value.decode("utf-8", "replace")) for value in addresses):
            self.findings.add(("Git identity requires a GitHub noreply email", label))
        self.add(label, message.decode("utf-8", "replace"))

    def finish(self):
        config = self.root / "default.toml"
        config.write_text("[extend]\nuseDefault = true\n", encoding="utf-8")
        ignore = self.root / "empty.gitleaksignore"
        ignore.touch()
        result = run([str(require_tool()), "dir", "--config", str(config),
                      "--gitleaks-ignore-path", str(ignore), "--ignore-gitleaks-allow",
                      "--log-level", "error", "--no-banner", "--max-decode-depth", "3",
                      "--report-format", "json", "--report-path", "-", "--exit-code", "42",
                      str(self.corpus)], allow=(0, 42))
        matches = json.loads(result.stdout) if result.stdout.strip() else []
        if result.returncode == 42 and not matches:
            raise GuardError("Gitleaks reported a match without returning its report")
        for row in matches or []:
            name = self.names.get(Path(row["File"]).name, "<unknown file>")
            token_hash = sha256(row["Secret"].encode())
            if token_hash not in SAFE_MATCHES.get((name, row["RuleID"]), set()):
                self.findings.add((f"credential pattern ({row['RuleID']})", safe_name(name)))
        for reason, name in sorted(self.findings):
            print(f"Privacy check: {reason} in {name}", file=sys.stderr)
        if self.findings:
            raise GuardError(f"{len(self.findings)} finding(s). Matching values were omitted")
        print(f"Privacy check passed for {self.files} file entries")


def commit_id(revision):
    if not OID.fullmatch(revision):
        raise GuardError("Expected a complete Git object ID")
    return git("rev-parse", "--verify", revision + "^{commit}").decode().strip()


def scan_git(scanner, head, base):
    commit = commit_id(head)
    relative = []
    if base and base.strip("0"):
        if not OID.fullmatch(base):
            raise GuardError("Expected a complete Git base object ID")
        check = run(["git", "cat-file", "-e", base + "^{commit}"], allow=(0, 1, 128))
        if check.returncode == 0:
            relative.append("^" + commit_id(base))
    if not relative:
        for baseline in sorted(INITIAL_BASELINES):
            result = run(["git", "merge-base", "--is-ancestor", baseline, commit], allow=(0, 1, 128))
            if result.returncode == 0:
                relative.append("^" + baseline)
    outgoing = git("rev-list", commit, *relative).decode().splitlines()
    if git("cat-file", "-t", head).strip() == b"tag":
        scanner.identity(f"tag {head[:12]}", git("cat-file", "tag", head))
    for revision in outgoing:
        scanner.identity(f"commit {revision[:12]}", git("cat-file", "commit", revision))
    files = set()
    # Both tip and intermediate snapshots matter. A disclosure can be added
    # and removed within the same push.
    for revision in dict.fromkeys([commit, *outgoing]):
        for item in git("ls-tree", "-rz", revision).split(b"\0"):
            if not item:
                continue
            header, name = item.split(b"\t", 1)
            _, kind, object_id = header.split()
            if kind == b"blob":
                files.add((object_id, os.fsdecode(name)))
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        for object_id, name in sorted(files):
            process.stdin.write(object_id + b"\n")
            process.stdin.flush()
            info = process.stdout.readline().split()
            if len(info) != 3 or info[0] != object_id or info[1] != b"blob":
                raise GuardError("Could not read a Git file")
            size = int(info[2])
            if size > MAX_FILE:
                raise GuardError("A Git blob exceeds the privacy scanner's safety limit")
            content = process.stdout.read(size)
            if len(content) != size or process.stdout.read(1) != b"\n":
                raise GuardError("Incomplete Git blob")
            scanner.scan(name, content)
        process.stdin.close()
        if process.wait():
            raise GuardError("Git object reader failed")


def pre_push(scanner):
    seen = set()
    for line in sys.stdin:
        fields = line.split()
        if len(fields) != 4:
            raise GuardError("Invalid pre-push ref input")
        _, head, _, base = fields
        if head.strip("0") and (head, base) not in seen:
            scan_git(scanner, head, base)
            seen.add((head, base))


def scan_dmg(scanner, image, checksum):
    if platform.system() != "Darwin":
        raise GuardError("Read-only signed DMG verification requires macOS")
    image = Path(image).resolve(strict=True)
    if image.suffix.lower() != ".dmg":
        raise GuardError("Expected a DMG file")
    content = Path(checksum).read_text(encoding="utf-8")
    record = re.fullmatch(r"([a-fA-F0-9]{64})  ([^\r\n]+)\n?", content)
    if not record or record[2] != image.name or file_sha256(image) != record[1].lower():
        raise GuardError("DMG SHA-256 differs from its one-file checksum")
    mount = scanner.root / "mount"
    mount.mkdir()
    run(["/usr/bin/hdiutil", "verify", str(image)])
    try:
        run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
             "-mountpoint", str(mount), str(image)])
        if not os.path.ismount(mount):
            raise GuardError("The DMG did not mount at the expected location")
        apps = [p for p in mount.glob("*.app") if p.is_dir() and not p.is_symlink()]
        if len(apps) != 1:
            raise GuardError("Expected one signed application in the release DMG")
        run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(apps[0])])
        def raise_walk_error(error):
            raise error

        for folder, dirs, files in os.walk(mount, followlinks=False, onerror=raise_walk_error):
            for name in [*dirs, *files]:
                path = Path(folder) / name
                label = path.relative_to(mount).as_posix()
                if path.is_symlink():
                    scanner.add(label, os.readlink(path))
                elif path.is_file():
                    with path.open("rb") as stream:
                        scanner.scan(label, bounded_read(stream))
    finally:
        if os.path.ismount(mount):
            run(["/usr/bin/hdiutil", "detach", str(mount)])
    if file_sha256(image) != record[1].lower():
        raise GuardError("The DMG changed during verification")


def main():
    os.umask(0o077)
    command = argparse.ArgumentParser(description=__doc__)
    subs = command.add_subparsers(dest="action", required=True)
    subs.add_parser("setup")
    subs.add_parser("install-tool")
    subs.add_parser("pre-push")
    source = subs.add_parser("git")
    source.add_argument("--head", required=True)
    source.add_argument("--base")
    package = subs.add_parser("dmg")
    package.add_argument("image")
    package.add_argument("--sha256-file", required=True)
    args = command.parse_args()
    try:
        if args.action == "setup":
            setup()
        elif args.action == "install-tool":
            install_tool()
        else:
            require_tool()
            with tempfile.TemporaryDirectory(prefix="privacy-guard-") as temporary:
                scan = Scan(temporary)
                if args.action == "git":
                    scan_git(scan, args.head, args.base)
                elif args.action == "pre-push":
                    pre_push(scan)
                else:
                    scan_dmg(scan, args.image, args.sha256_file)
                scan.finish()
    except GuardError as error:
        print(f"Privacy guard stopped: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, RuntimeError, tarfile.TarError, zipfile.BadZipFile) as error:
        print(f"Privacy guard could not complete ({type(error).__name__})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
