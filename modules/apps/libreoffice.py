"""Merges declared LibreOffice registry properties into registrymodifications.xcu when soffice is closed."""

from collections.abc import Mapping
import io
import json
from pathlib import Path
import subprocess
import sys
from xml.etree import ElementTree as ET  # ruff: ignore[suspicious-xml-etree-import]
lazy import contextlib
lazy import tempfile

# --- [CONSTANTS] ------------------------------------------------------------------------

OOR = "http://openoffice.org/2001/registry"
OOR_PATH = f"{{{OOR}}}path"
OOR_NAME = f"{{{OOR}}}name"
OOR_OP = f"{{{OOR}}}op"
EX_TEMPFAIL = 75

# --- [OPERATIONS] -----------------------------------------------------------------------


def desired_pairs(spec: Mapping[str, Mapping[str, str]], /) -> frozendict[tuple[str, str], str]:
    """Flatten section/property map to (oor:path, oor:name) -> value."""
    return frozendict({(f"/org.openoffice.Office.Common/{section}", name): value for section, props in spec.items() for name, value in props.items()})


def parse_xcu(raw: bytes, /) -> tuple[ET.ElementTree[ET.Element], ET.Element, frozendict[str, str]]:
    """Parse XML and capture every xmlns declaration from one in-memory snapshot."""
    tree: ET.ElementTree[ET.Element] | None = None
    namespaces: dict[str, str] = {}
    for event, elem in ET.iterparse(io.BytesIO(raw), events=("start", "start-ns")):  # ruff: ignore[suspicious-xml-element-tree-usage]
        match event, elem:
            case "start-ns", (prefix, uri) if prefix:
                namespaces[prefix] = uri
            case "start", ET.Element() as node if tree is None:
                tree = ET.ElementTree(node)
    if tree is None or (root := tree.getroot()) is None:
        raise ET.ParseError("empty XML document")
    return tree, root, frozendict(namespaces)


def is_satisfied(root: ET.Element, targets: Mapping[tuple[str, str], str], /) -> bool:
    """Return True when every target has exactly one prop, with fuse op and exact single value."""
    matches = tuple(
        (key, prop)
        for item in root.findall("item")
        for prop in item.findall("prop")
        if (key := (item.get(OOR_PATH) or "", prop.get(OOR_NAME) or "")) in targets
    )
    return len(matches) == len(targets) == len({k for k, _ in matches}) and all(
        prop.get(OOR_OP) == "fuse" and [val.text or "" for val in prop.findall("value")] == [targets[key]] for key, prop in matches
    )


def apply_targets(root: ET.Element, targets: Mapping[tuple[str, str], str], namespaces: Mapping[str, str], /) -> None:
    """Replace declared properties and pin value-referenced xmlns declarations on root."""
    for item in tuple(root.findall("item")):
        path = item.get(OOR_PATH) or ""
        matched = tuple(prop for prop in item.findall("prop") if (path, prop.get(OOR_NAME) or "") in targets)
        for prop in matched:
            item.remove(prop)
        if matched and not len(item) and not (item.text or "").strip() and len(item.attrib) == 1:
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
    if is_satisfied(root, targets):
        return 0
    if dry_run:
        sys.stdout.write(f"update {xcu}\n")
        return 0
    for prefix, uri in namespaces.items():
        ET.register_namespace(prefix, uri)
    apply_targets(root, targets, namespaces)
    with contextlib.ExitStack() as stack:
        with tempfile.NamedTemporaryFile(dir=xcu.parent, prefix=f".{xcu.name}.", delete=False) as handle:
            tmp = Path(handle.name)
            stack.callback(tmp.unlink, missing_ok=True)
            tree.write(handle, encoding="utf-8", xml_declaration=True)
        tmp.chmod(xcu.stat().st_mode)
        if xcu.read_bytes() != original or soffice_running():
            return EX_TEMPFAIL
        tmp.replace(xcu)
        stack.pop_all()
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1], sys.argv[2], dry_run=len(sys.argv) > 3 and sys.argv[3] == "--dry"))
