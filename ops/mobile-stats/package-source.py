"""Build the RU install package with no credentials, using an explicit allowlist."""
import hashlib
from pathlib import Path
import sys
import tarfile

root = Path(__file__).parent
dest = Path(sys.argv[1]) / "mobile-stats-RU.tar.gz"
files = ("install-source.sh", "collect.sh", "export.sql", "upload.py", "source-access.sql",
         "mobile-stats.service", "mobile-stats.timer", "RU.md")
with tarfile.open(dest, "w:gz") as archive:
    for name in files:
        source = root / name
        if not source.is_file() or source.is_symlink():
            sys.exit("Unexpected source: " + name)
        archive.add(source, arcname="mobile-stats-RU/" + name, recursive=False)
digest = hashlib.sha256(dest.read_bytes()).hexdigest()
dest.with_name(dest.name + ".sha256").write_text(f"{digest}  {dest.name}\n")
print(digest)
