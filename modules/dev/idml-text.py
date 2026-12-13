# /// script
# dependencies = ["defusedxml"]
# ///
"""Print each part of an InDesign IDML package, XML parts indented, as git textconv input."""

from pathlib import Path
import sys
from zipfile import ZipFile

from defusedxml.minidom import parseString

# --- [COMPOSITION] ----------------------------------------------------------------------

with ZipFile(Path(sys.argv[1])) as package:
    sys.stdout.writelines(f"== {name}\n" + (parseString(package.read(name)).toprettyxml(indent="  ") if name.endswith(".xml") else "") for name in sorted(package.namelist()))
