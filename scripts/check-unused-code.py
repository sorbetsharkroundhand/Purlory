#!/usr/bin/env python3
"""Verify that production Swift declarations in Sources/ are referenced in Sources/ or Tests/.

Uses Xcode's libIndexStore.dylib over SwiftPM's pre-built index store so full-repo
analysis completes in ~1-2 seconds without invoking SourceKit per file.
"""
import argparse
import ctypes
import os
import re
import subprocess
import sys

DECL_ROLES = (1 << 0) | (1 << 1)
REF_ROLES = (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5) | (1 << 7)
IMPLICIT_ROLE = 1 << 8
REL_CHILDOF = 1 << 9
REL_BASEOF = 1 << 10
REL_OVERRIDE = 1 << 11
REL_CONTAINEDBY = 1 << 16
PROP_LOCAL = 1 << 6

SKIP_KINDS = {
    9,   # extension
    16,  # getter
    17,  # setter
    18,  # accessor
    25,  # parameter
}

ALWAYS_SKIP_NAMES = {
    "CodingKeys",
    "__preview__body",
    "animatableData",
    "body",
    "deinit",
    "description",
    "errorDescription",
    "hash(into:)",
    "id",
    "init()",
    "init(from:)",
    "encode(to:)",
    "main()",
    "makeBody(configuration:)",
    "makeCoordinator()",
    "makeNSView(context:)",
    "makeNSViewController(context:)",
    "path(in:)",
    "sizeThatFits(_:nsView:context:)",
    "transferRepresentation",
    "updateNSView(_:context:)",
    "updateNSViewController(_:context:)",
}

CODABLE_BASE_NAMES = {"Codable", "Decodable", "Encodable", "CodingKey", "CaseIterable", "RawRepresentable"}
SWIFT_SYNTH_TYPE_PATTERN = re.compile(r"\b(Codable|Decodable|Encodable|CodingKey)\b")
OBJC_ATTR_PATTERN = re.compile(r"@(?:objc|IBAction|IBOutlet|main|NSApplicationDelegateAdaptor|Entry|FocusedValue)\b")


class StrRef(ctypes.Structure):
    _fields_ = [("data", ctypes.c_char_p), ("length", ctypes.c_size_t)]


def sref(ref):
    if not ref.data or ref.length == 0:
        return ""
    return ctypes.string_at(ref.data, ref.length).decode("utf-8", errors="replace")


def load_libindexstore():
    toolchain = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
    lib_path = os.path.join(toolchain, "Toolchains/XcodeDefault.xctoolchain/usr/lib/libIndexStore.dylib")
    lib = ctypes.CDLL(lib_path)

    lib.indexstore_store_create.restype = ctypes.c_void_p
    lib.indexstore_store_create.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p)]
    lib.indexstore_error_get_description.restype = ctypes.c_char_p
    lib.indexstore_error_get_description.argtypes = [ctypes.c_void_p]
    lib.indexstore_error_dispose.argtypes = [ctypes.c_void_p]
    lib.indexstore_store_dispose.argtypes = [ctypes.c_void_p]

    unit_cb = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, StrRef)
    lib.indexstore_store_units_apply_f.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_void_p, unit_cb]

    lib.indexstore_unit_reader_create.restype = ctypes.c_void_p
    lib.indexstore_unit_reader_create.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p)]
    lib.indexstore_unit_reader_dispose.argtypes = [ctypes.c_void_p]
    lib.indexstore_unit_reader_is_system_unit.restype = ctypes.c_bool
    lib.indexstore_unit_reader_is_system_unit.argtypes = [ctypes.c_void_p]
    lib.indexstore_unit_reader_get_main_file.restype = StrRef
    lib.indexstore_unit_reader_get_main_file.argtypes = [ctypes.c_void_p]
    lib.indexstore_unit_reader_get_module_name.restype = StrRef
    lib.indexstore_unit_reader_get_module_name.argtypes = [ctypes.c_void_p]

    dep_cb = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    lib.indexstore_unit_reader_dependencies_apply_f.argtypes = [ctypes.c_void_p, ctypes.c_void_p, dep_cb]
    lib.indexstore_unit_dependency_get_kind.restype = ctypes.c_int
    lib.indexstore_unit_dependency_get_kind.argtypes = [ctypes.c_void_p]
    lib.indexstore_unit_dependency_get_filepath.restype = StrRef
    lib.indexstore_unit_dependency_get_filepath.argtypes = [ctypes.c_void_p]
    lib.indexstore_unit_dependency_get_name.restype = StrRef
    lib.indexstore_unit_dependency_get_name.argtypes = [ctypes.c_void_p]

    lib.indexstore_record_reader_create.restype = ctypes.c_void_p
    lib.indexstore_record_reader_create.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p)]
    lib.indexstore_record_reader_dispose.argtypes = [ctypes.c_void_p]

    occ_cb = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    lib.indexstore_record_reader_occurrences_apply_f.argtypes = [ctypes.c_void_p, ctypes.c_void_p, occ_cb]
    lib.indexstore_occurrence_get_symbol.restype = ctypes.c_void_p
    lib.indexstore_occurrence_get_symbol.argtypes = [ctypes.c_void_p]
    lib.indexstore_occurrence_get_roles.restype = ctypes.c_uint64
    lib.indexstore_occurrence_get_roles.argtypes = [ctypes.c_void_p]
    lib.indexstore_occurrence_get_line_col.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_uint),
        ctypes.POINTER(ctypes.c_uint),
    ]

    rel_cb = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    lib.indexstore_occurrence_relations_apply_f.argtypes = [ctypes.c_void_p, ctypes.c_void_p, rel_cb]
    lib.indexstore_symbol_relation_get_roles.restype = ctypes.c_uint64
    lib.indexstore_symbol_relation_get_roles.argtypes = [ctypes.c_void_p]
    lib.indexstore_symbol_relation_get_symbol.restype = ctypes.c_void_p
    lib.indexstore_symbol_relation_get_symbol.argtypes = [ctypes.c_void_p]

    lib.indexstore_symbol_get_usr.restype = StrRef
    lib.indexstore_symbol_get_usr.argtypes = [ctypes.c_void_p]
    lib.indexstore_symbol_get_name.restype = StrRef
    lib.indexstore_symbol_get_name.argtypes = [ctypes.c_void_p]
    lib.indexstore_symbol_get_kind.restype = ctypes.c_int
    lib.indexstore_symbol_get_kind.argtypes = [ctypes.c_void_p]
    lib.indexstore_symbol_get_properties.restype = ctypes.c_uint64
    lib.indexstore_symbol_get_properties.argtypes = [ctypes.c_void_p]

    return lib, unit_cb, dep_cb, occ_cb, rel_cb


def default_index_store():
    candidates = [
        ".build/arm64-apple-macosx/debug/index/store",
        ".build/x86_64-apple-macosx/debug/index/store",
        ".build/debug/index/store",
    ]
    for path in candidates:
        if os.path.isdir(path):
            return path
    return candidates[0]


def has_objc_or_runtime_attr(lines, line_num):
    start = max(0, line_num - 3)
    end = min(len(lines), line_num)
    return any(OBJC_ATTR_PATTERN.search(lines[i]) for i in range(start, end))


def scan_index_store(store_path, repo):
    lib, unit_cb, dep_cb, occ_cb, rel_cb = load_libindexstore()
    err = ctypes.c_void_p()
    store = lib.indexstore_store_create(store_path.encode(), ctypes.byref(err))
    if not store:
        msg = lib.indexstore_error_get_description(err).decode(errors="replace")
        lib.indexstore_error_dispose(err)
        raise RuntimeError(f"Failed to open index store {store_path}: {msg}")

    records = {}

    def on_unit(_ctx, uname):
        e = ctypes.c_void_p()
        ur = lib.indexstore_unit_reader_create(store, sref(uname).encode(), ctypes.byref(e))
        if not ur:
            return True
        if not lib.indexstore_unit_reader_is_system_unit(ur):
            mod = sref(lib.indexstore_unit_reader_get_module_name(ur))
            main_file = sref(lib.indexstore_unit_reader_get_main_file(ur))
            if mod.startswith("Purlory") or main_file.startswith(repo):
                def on_dep(_c, dep):
                    if lib.indexstore_unit_dependency_get_kind(dep) == 2:
                        fp = sref(lib.indexstore_unit_dependency_get_filepath(dep))
                        if fp.startswith(repo + "/Sources/") or fp.startswith(repo + "/Tests/"):
                            records[sref(lib.indexstore_unit_dependency_get_name(dep))] = fp
                    return True

                lib.indexstore_unit_reader_dependencies_apply_f(ur, None, dep_cb(on_dep))
        lib.indexstore_unit_reader_dispose(ur)
        return True

    lib.indexstore_store_units_apply_f(store, 0, None, unit_cb(on_unit))

    decls = {}
    refs = set()
    overrides = set()
    parent_of = {}
    base_names_of = {}
    protocol_members = {}

    for rec_name, fp in records.items():
        e = ctypes.c_void_p()
        rr = lib.indexstore_record_reader_create(store, rec_name.encode(), ctypes.byref(e))
        if not rr:
            continue
        is_source = fp.startswith(repo + "/Sources/")

        def on_occ(_c, occ):
            sym = lib.indexstore_occurrence_get_symbol(occ)
            roles = lib.indexstore_occurrence_get_roles(occ)
            usr = sref(lib.indexstore_symbol_get_usr(sym))
            if not usr:
                return True
            if roles & REF_ROLES:
                refs.add(usr)
            if roles & DECL_ROLES:
                def on_rel(_rc, rel):
                    rel_roles = lib.indexstore_symbol_relation_get_roles(rel)
                    rel_sym = lib.indexstore_symbol_relation_get_symbol(rel)
                    rel_usr = sref(lib.indexstore_symbol_get_usr(rel_sym))
                    rel_name = sref(lib.indexstore_symbol_get_name(rel_sym))
                    if rel_roles & REL_OVERRIDE:
                        overrides.add(usr)
                    if (rel_roles & (REL_CHILDOF | REL_CONTAINEDBY)) and rel_usr:
                        parent_of[usr] = rel_usr
                        if lib.indexstore_symbol_get_kind(rel_sym) == 7:
                            protocol_members.setdefault(rel_usr, set()).add(sref(lib.indexstore_symbol_get_name(sym)))
                    if (rel_roles & REL_BASEOF) and rel_name:
                        base_names_of.setdefault(usr, set()).add(rel_name)
                    return True

                lib.indexstore_occurrence_relations_apply_f(occ, None, rel_cb(on_rel))

            if is_source and (roles & DECL_ROLES) and not (roles & IMPLICIT_ROLE):
                kind = lib.indexstore_symbol_get_kind(sym)
                props = lib.indexstore_symbol_get_properties(sym)
                if kind in SKIP_KINDS or (props & PROP_LOCAL):
                    return True
                name = sref(lib.indexstore_symbol_get_name(sym))
                ln = ctypes.c_uint()
                col = ctypes.c_uint()
                lib.indexstore_occurrence_get_line_col(occ, ctypes.byref(ln), ctypes.byref(col))
                decls[usr] = (name, kind, fp, ln.value)
            return True

        lib.indexstore_record_reader_occurrences_apply_f(rr, None, occ_cb(on_occ))
        lib.indexstore_record_reader_dispose(rr)

    lib.indexstore_store_dispose(store)

    # Any reference to a member marks its owning type as referenced.
    live_parents = set()
    for ref_usr in refs:
        cur = parent_of.get(ref_usr)
        seen = set()
        while cur and cur not in seen:
            seen.add(cur)
            live_parents.add(cur)
            cur = parent_of.get(cur)
    refs |= live_parents

    # Collect known protocol member names for types conforming to local/system protocols.
    file_cache = {}
    def get_lines(path):
        if path not in file_cache:
            try:
                with open(path, encoding="utf-8", errors="replace") as f:
                    file_cache[path] = f.read().splitlines()
            except OSError:
                file_cache[path] = []
        return file_cache[path]

    codable_types = set()
    for usr, bases in base_names_of.items():
        if bases & CODABLE_BASE_NAMES:
            codable_types.add(usr)
    for usr, (_name, kind, fp, ln) in decls.items():
        if kind in (5, 6, 8) and 0 < ln <= len(get_lines(fp)):
            if SWIFT_SYNTH_TYPE_PATTERN.search(get_lines(fp)[ln - 1]):
                codable_types.add(usr)

    all_protocol_member_names = set()
    for members in protocol_members.values():
        all_protocol_member_names |= members

    unused = []
    for usr, (name, kind, fp, ln) in decls.items():
        if usr in refs or usr in overrides:
            continue
        if name in ALWAYS_SKIP_NAMES or name.startswith("operator"):
            continue
        parent = parent_of.get(usr)
        if kind in (15, 19) and parent in codable_types:
            continue
        if kind in (12, 19, 21) and name in all_protocol_member_names and parent and base_names_of.get(parent):
            continue
        if name.startswith("init(") and parent in codable_types:
            continue
        if has_objc_or_runtime_attr(get_lines(fp), ln):
            continue
        # Skip test-only helper hooks explicitly named _test* only if needed? No, flag unused ones too.
        unused.append((os.path.relpath(fp, repo), ln, kind, name))

    unused.sort()
    return unused


def load_allowlist(path):
    if not path or not os.path.exists(path):
        return set()
    allowed = set()
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.split("#", 1)[0].strip()
            if line:
                allowed.add(line)
    return allowed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--index-store", default=default_index_store(), help="Path to SwiftPM index store")
    parser.add_argument("--allowlist", default="scripts/unused-code-allowlist.txt", help="Optional allowlist path")
    args = parser.parse_args()

    repo = os.getcwd()
    if not os.path.isdir(args.index_store):
        print(f"error: index store not found at {args.index_store}; run `swift build --build-tests` first", file=sys.stderr)
        return 2

    unused = scan_index_store(args.index_store, repo)
    allowed = load_allowlist(args.allowlist)
    filtered = [item for item in unused if f"{item[0]}:{item[3]}" not in allowed]

    if not filtered:
        print("All Sources/ declarations are referenced (0 unused declarations)")
        return 0

    for rel, ln, _kind, name in filtered:
        print(f"{rel}:{ln}:1: error: unused declaration '{name}' (not referenced in Sources/ or Tests/)")
    print(f"Found {len(filtered)} unused declaration(s)", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
