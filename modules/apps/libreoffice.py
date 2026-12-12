"""Merges declared LibreOffice registry properties into registrymodifications.xcu when soffice is closed."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from xml.etree import ElementTree as ET  # ruff: ignore[suspicious-xml-etree-import]

# --- [CONSTANTS] ------------------------------------------------------------------------

OOR = "http://openoffice.org/2001/registry"
OOR_PATH = f"{{{OOR}}}path"
OOR_NAME = f"{{{OOR}}}name"
OOR_OP = f"{{{OOR}}}op"
EX_TEMPFAIL = 75

# --- [TYPES] ----------------------------------------------------------------------------


class NamespaceTreeBuilder(ET.TreeBuilder):
    """TreeBuilder that captures xmlns prefix bindings during a single XML parse pass."""

    def __init__(self) -> None:
        """Initialize the XML tree builder and namespace map."""
        super().__init__()
        self.namespaces: dict[str, str] = {}

    def start_ns(self, prefix: str, uri: str) -> None:
        """Record each non-empty xmlns prefix declaration encountered during parsing."""
        if prefix:
            self.namespaces[prefix] = uri


# --- [OPERATIONS] -----------------------------------------------------------------------


def desired_pairs(spec: dict[str, dict[str, str]]) -> dict[tuple[str, str], str]:
    """Flatten section/property map to (oor:path, oor:name) -> value."""
    return {(f"/org.openoffice.Office.Common/{section}", name): value for section, props in spec.items() for name, value in props.items()}


def parse_xcu(raw: bytes) -> tuple[ET.ElementTree[ET.Element], ET.Element, dict[str, str]]:
    """Parse XML and capture every xmlns declaration from one in-memory snapshot."""
    builder = NamespaceTreeBuilder()
    root = ET.fromstring(raw, parser=ET.XMLParser(target=builder))  # ruff: ignore[suspicious-xml-element-tree-usage]
    return ET.ElementTree(root), root, builder.namespaces


def is_satisfied(root: ET.Element, targets: dict[tuple[str, str], str]) -> bool:
    """Return True when every target has exactly one prop, with fuse op and exact single value."""
    for (path, name), expected in targets.items():
        props = [prop for item in root.findall("item") if item.get(OOR_PATH) == path for prop in item.findall("prop") if prop.get(OOR_NAME) == name]
        if len(props) != 1 or props[0].get(OOR_OP) != "fuse":
            return False
        vals = props[0].findall("value")
        if len(vals) != 1 or (vals[0].text or "") != expected:
            return False
    return True


def apply_targets(root: ET.Element, targets: dict[tuple[str, str], str], namespaces: dict[str, str]) -> None:
    """Replace declared properties and pin value-referenced xmlns declarations on root."""
    for item in tuple(root.findall("item")):
        path = item.get(OOR_PATH) or ""
        removed = False
        for prop in tuple(item.findall("prop")):
            if (path, prop.get(OOR_NAME) or "") in targets:
                item.remove(prop)
                removed = True
        if removed and not len(item) and not (item.text or "").strip() and len(item.attrib) == 1:
            root.remove(item)
    for (path, name), value in targets.items():
        item = ET.SubElement(root, "item", {OOR_PATH: path})
        item.tail = "\n"
        prop = ET.SubElement(item, "prop", {OOR_NAME: name, OOR_OP: "fuse"})
        ET.SubElement(prop, "value").text = value
    used_uris = {tag[1:end] for elem in root.iter() for tag in (elem.tag, *elem.attrib) if tag.startswith("{") and (end := tag.find("}")) > 1}
    for prefix, uri in namespaces.items():
        if uri not in used_uris:
            root.set(f"xmlns:{prefix}", uri)


def soffice_running() -> bool:
    """Return True when LibreOffice (soffice) is currently running."""
    return subprocess.run(("/usr/bin/pgrep", "-qx", "soffice"), check=False).returncode == 0


# --- [COMPOSITION] ----------------------------------------------------------------------


def main(xcu_arg: str, spec_json: str, *, dry_run: bool) -> int:
    """Merge targets into xcu atomically unless already satisfied, soffice runs, or dry_run is set."""
    xcu = Path(xcu_arg)
    if not xcu.is_file() or soffice_running():
        return EX_TEMPFAIL
    original = xcu.read_bytes()
    targets = desired_pairs(json.loads(spec_json))
    tree, root, namespaces = parse_xcu(original)
    for prefix, uri in namespaces.items():
        ET.register_namespace(prefix, uri)
    if is_satisfied(root, targets):
        return 0
    if dry_run:
        sys.stdout.write(f"update {xcu}\n")
        return 0
    apply_targets(root, targets, namespaces)
    fd, tmp_name = tempfile.mkstemp(dir=xcu.parent, prefix=f".{xcu.name}.")
    os.close(fd)
    tmp = Path(tmp_name)
    try:
        tree.write(tmp, encoding="utf-8", xml_declaration=True)
        tmp.chmod(xcu.stat().st_mode)
        if xcu.read_bytes() == original and not soffice_running():
            tmp.replace(xcu)
        else:
            tmp.unlink(missing_ok=True)
            return EX_TEMPFAIL
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1], sys.argv[2], dry_run=len(sys.argv) > 3 and sys.argv[3] == "--dry"))
