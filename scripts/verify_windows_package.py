"""Check the x64 Windows 7 SP1 package's PE headers and imports."""

import argparse
from pathlib import Path

import pefile


REQUIRED_FILES = (
    "GhostWireDesktop.exe",
    "ghostwire.dll",
    "Qt5Core.dll",
    "Qt5Gui.dll",
    "Qt5Network.dll",
    "Qt5Widgets.dll",
    "platforms/qwindows.dll",
    "libcrypto-1_1-x64.dll",
    "libssl-1_1-x64.dll",
    "msvcp140.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    "ucrtbase.dll",
    "api-ms-win-crt-runtime-l1-1-0.dll",
)

POST_WIN7_IMPORTS = {
    b"CreateFile2",
    b"GetSystemTimePreciseAsFileTime",
    b"ProcessPrng",
    b"SetThreadDescription",
    b"WaitOnAddress",
    b"WakeByAddressAll",
    b"WakeByAddressSingle",
}


def read_pe(path, directories):
    # QtGui exports over 25,000 symbols, above pefile's default limit.
    with pefile.PE(str(path), fast_load=True, max_symbol_exports=65536) as pe:
        pe.parse_data_directories(
            directories=[pefile.DIRECTORY_ENTRY[name] for name in directories]
        )
        return pe


def verify(package, system32):
    errors = [
        f"Missing package file: {name}"
        for name in REQUIRED_FILES
        if not (package / name).is_file()
    ]
    images = sorted(
        path for path in package.rglob("*")
        if path.is_file() and path.suffix.lower() in {".dll", ".exe"}
    )
    modules = {path.name.lower(): path for path in package.iterdir() if path.is_file()}
    system_modules = (
        {path.name.lower(): path for path in system32.iterdir() if path.is_file()}
        if system32 else {}
    )
    exports = {}

    def resolve(module, symbol, visited=frozenset()):
        module_path = modules.get(module) or system_modules.get(module)
        if module_path is None:
            # With no reference image, check bundled dependencies and API sets.
            return system32 is None and not module.startswith(("api-ms-", "ext-ms-"))
        if module not in exports:
            pe = read_pe(module_path, ["IMAGE_DIRECTORY_ENTRY_EXPORT"])
            items = getattr(pe, "DIRECTORY_ENTRY_EXPORT", None)
            exports[module] = {}
            if items:
                for item in items.symbols:
                    exports[module][item.ordinal] = item.forwarder
                    if item.name is not None:
                        exports[module][item.name] = item.forwarder
        if symbol not in exports[module] or (module, symbol) in visited:
            return False
        forwarder = exports[module][symbol]
        if forwarder is None:
            return True
        target, entry = forwarder.rsplit(b".", 1)
        target = target.decode("ascii").lower()
        if not target.endswith(".dll"):
            target += ".dll"
        if entry.startswith(b"#"):
            entry = int(entry[1:])
        return resolve(target, entry, visited | {(module, symbol)})

    for path in images:
        name = path.relative_to(package).as_posix()
        try:
            pe = read_pe(path, ["IMAGE_DIRECTORY_ENTRY_IMPORT", "IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT"])
            header = pe.OPTIONAL_HEADER
            if pe.FILE_HEADER.Machine != 0x8664:
                errors.append(f"{name}: expected x64")
            version = (header.MajorSubsystemVersion, header.MinorSubsystemVersion)
            # UCRT also ships export-only API-set forwarders without an entry point.
            if header.AddressOfEntryPoint and version > (6, 1):
                errors.append(f"{name}: subsystem version {version[0]}.{version[1]} exceeds 6.1")
            imports = getattr(pe, "DIRECTORY_ENTRY_IMPORT", [])
            imports += getattr(pe, "DIRECTORY_ENTRY_DELAY_IMPORT", [])
            for dependency in imports:
                module = dependency.dll.decode("ascii").lower()
                for entry in dependency.imports:
                    symbol = entry.name if entry.name is not None else entry.ordinal
                    if symbol in POST_WIN7_IMPORTS or not resolve(module, symbol):
                        label = symbol.decode("ascii") if isinstance(symbol, bytes) else f"#{symbol}"
                        errors.append(f"{name}: unavailable on Windows 7 SP1: {module}!{label}")
        except (OSError, pefile.PEFormatError, UnicodeError) as error:
            errors.append(f"{name}: {error}")

    if errors:
        raise SystemExit("\n".join(sorted(set(errors))))
    reference = f" using {system32}" if system32 else ""
    print(f"Checked {len(images)} x64 PE files{reference}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path, help="Staged MSI/ZIP payload")
    parser.add_argument("--system32", type=Path, help="System32 from a Windows 7 SP1 x64 image")
    args = parser.parse_args()
    if not args.package.is_dir() or (args.system32 is not None and not args.system32.is_dir()):
        parser.error("Package and reference paths must be directories")
    verify(args.package, args.system32)
