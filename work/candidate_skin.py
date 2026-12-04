import hashlib
from pathlib import Path
import shutil


ASSET_DIRECTORY = Path("assets/candidate-skin")
SKIN_DIRECTORY = Path("Contents/Resources/Skins")
DEFAULT_SKIN = SKIN_DIRECTORY / "搜狗输入法默认皮肤"

# Replace the S badge with the HaoGou H in the native light and dark candidate skins.
REPLACEMENTS = {
    "Skin/chars_0.png": (
        "f4d15875c8d738a3ef7a4afa30474b571b568a8c66d56b93de248fb43971925f",
        "2038e3cbd71e7ea840130849f015a31d28cdcb686aa992d8c545d4634470c251"),
    "Skin/chars_0@2x.png": (
        "e1a2dcb8b5ef87acd5194c50cfe14f162dbbd26e2080535f7df08f27bf92ef63",
        "325de7554ebf7226de8ca50c5a131776b066562dd52070fc0453956d7cb6373a"),
    "Skin/chars_0_10.png": (
        "1d1724383764b45a6c61326a77d2d817fb080770bbb7615f18e4c5877a86a572",
        "0004e2a0439bc31ec77ff09b3e838a9a3e8f18110a6b94eaa5790fe8754a4a8b"),
    "Skin/chars_0_10@2x.png": (
        "576b40c16a71d43bb11b9a6531801b161a9748678dac71dc14d6fc838cac8692",
        "98fc3c98a7d5d8e1da8466383d59a5a729ead9cb7bc9ce101c0312934aad31db"),
    "SkinDark/chars_0.png": (
        "a2dd844edeb7cdfabbb03a22d6d19929926c03909f0e8a5b4e1e31cb4876bdc9",
        "174000932bfac4282c89428fa8f12137eaa5e1eb034b2e6ce45ede573c319dee"),
    "SkinDark/chars_0@2x.png": (
        "01c904dd6b2bd752367e878d5a6c5843c87232b4720c26113ac6a201d31095aa",
        "576256be0c2275e1f630b9c3bf5d5207d69cfbe482a0e8b7ed156be3783c85b3"),
    "SkinDark/chars_0_10.png": (
        "220da884e7f21915bae336532fc994e98dc01e7093e980c6abf24e4f90fa9aeb",
        "a2540833e3c126b00a85d24b7805ac4251c41511a253335ca63153030dd01fbf"),
    "SkinDark/chars_0_10@2x.png": (
        "cf2615c01e6cb521fa05c6090b6760cc2f7163b25d92cc5887932af2fd711661",
        "28a641eeb3e90c8284d1910cfeea50c6bd4802329f8635f5435ce150166c136a"),
}


def asset_path(name):
    return ASSET_DIRECTORY / "out" / name.replace("/", "_")


def digest(path):
    if path.is_symlink():
        raise RuntimeError("Candidate skin resources must not redirect through links: " + str(path))
    return hashlib.sha256(path.read_bytes()).hexdigest()


def install(app, work):
    for name, (original, replacement) in REPLACEMENTS.items():
        target = app / DEFAULT_SKIN / name
        asset = work / asset_path(name)
        if target.resolve() != target.absolute() or asset.resolve() != asset.absolute():
            raise RuntimeError("Candidate badge paths must not redirect through links: " + name)
        if digest(target) != original or digest(asset) != replacement:
            raise RuntimeError("Candidate badge does not match its registered hashes: " + name)
        shutil.copy2(asset, target)


def allows_replacement(relative, before, after):
    path = Path(relative)
    return (path.is_relative_to(DEFAULT_SKIN)
            and REPLACEMENTS.get(path.relative_to(DEFAULT_SKIN).as_posix()) == (before, after))


def verify(source, app, retained_skins):
    def inventory(bundle):
        root = bundle / SKIN_DIRECTORY
        if root.resolve() != root.absolute():
            raise RuntimeError("Candidate skin directories must not redirect through links")
        files = {}
        for skin in retained_skins:
            directory = root / skin
            for path in [directory, *directory.rglob("*")]:
                if path.is_symlink():
                    raise RuntimeError("Candidate skin resources must not redirect through links: " + str(path))
                if path.is_file():
                    files[path.relative_to(bundle).as_posix()] = digest(path)
        return files

    expected = inventory(source)
    for name, (original, replacement) in REPLACEMENTS.items():
        relative = (DEFAULT_SKIN / name).as_posix()
        if expected.get(relative) != original:
            raise RuntimeError("Original candidate badge does not match its registered hash: " + name)
        expected[relative] = replacement
    if expected != inventory(app):
        raise RuntimeError("Retained candidate skin resources differ from the registered replacements and original files")
    return {"registered_badge_replacements": len(REPLACEMENTS), "retained_skin_files_verified": len(expected)}
