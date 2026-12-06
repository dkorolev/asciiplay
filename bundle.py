"""Write the app, extension, and Service Management bundle metadata."""
from pathlib import Path
import plistlib
import sys

app, extension = map(Path, sys.argv[1:])
cast_type = "org.asciiplay.asciicast"
imported = {
    "UTTypeIdentifier": cast_type,
    "UTTypeDescription": "Asciinema Recording",
    "UTTypeConformsTo": ["public.data"],
    "UTTypeTagSpecification": {"public.filename-extension": ["cast"]},
}


def write(path, values):
    with path.open("wb") as output:
        plistlib.dump(values, output)


def info(path, name, identifier, package, **values):
    write(path / "Info.plist", {
        "CFBundleExecutable": name,
        "CFBundleName": name,
        "CFBundleIdentifier": identifier,
        "CFBundlePackageType": package,
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
        "LSMinimumSystemVersion": "14.0",
        "UTImportedTypeDeclarations": [imported],
        **values,
    })


info(app, "AsciiPlay", "org.asciiplay.app", "APPL", CFBundleDocumentTypes=[{
    "CFBundleTypeName": "Asciinema Recording",
    "CFBundleTypeRole": "Viewer",
    "LSHandlerRank": "Alternate",
    "LSItemContentTypes": [cast_type],
}], CFBundleIconFile="AsciiPlay.icns", NSHighResolutionCapable=True)
info(extension, "CastPreview", "org.asciiplay.app.preview", "XPC!", NSExtension={
    "NSExtensionPointIdentifier": "com.apple.quicklook.preview",
    "NSExtensionPrincipalClass": "PreviewController",
    "NSExtensionAttributes": {"QLSupportedContentTypes": [cast_type], "QLSupportsSearchableItems": False},
})
write(app / "Library/LaunchAgents/org.asciiplay.finder.plist", {
    "Label": "org.asciiplay.finder",
    "BundleProgram": "Contents/MacOS/AsciiPlayFinder",
    "RunAtLoad": True,
})
