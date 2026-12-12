"""Drive the compiled CLI with synthetic staged descriptors, never a Photos library."""
import copy
import json
import pathlib
import subprocess
import sys
import tempfile

binary = pathlib.Path(sys.argv[1]).resolve()
fixture = {
    "id": "C849BB19-9868-4A5A-811D-C3E5FD5AC195",
    "destination": {"provider": "oneDrive", "accountID": "fixture-account", "folderID": "fixture-folder"},
    "originals": [
        {"objectKey": "a" * 64, "sha256": "d" * 64, "byteCount": 79, "directoryName": "missing-fixture-a"},
        {"objectKey": "b" * 64, "sha256": "e" * 64, "byteCount": 21, "directoryName": "missing-fixture-b"},
    ],
}


def run(directory, content, *extra):
    return subprocess.run(
        [binary, "review-copy-plan", *extra], input=content,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=directory, timeout=10, check=False,
    )


def encoded(manifest):
    return json.dumps(manifest).encode()


with tempfile.TemporaryDirectory() as directory:
    output = run(directory, encoded(fixture))
    assert output.returncode == 0, output.stderr
    assert output.stderr == b""
    expected = {
        "planID": fixture["id"], "destination": fixture["destination"], "totalBytes": 100,
        "resources": [
            {key: row[key] for key in ("objectKey", "sha256", "byteCount")}
            for row in fixture["originals"]
        ],
    }
    assert json.loads(output.stdout) == expected, output.stdout

    changed = copy.deepcopy(fixture)
    changed["originals"][0]["sha256"] = "f" * 64
    changed_result = run(directory, encoded(changed))
    assert changed_result.returncode == 0, changed_result.stderr
    assert json.loads(changed_result.stdout)["resources"][0]["sha256"] == "f" * 64
    invalid = copy.deepcopy(fixture)
    invalid["originals"][1] = invalid["originals"][0]
    for content in (b"", b"malformed", encoded(invalid), encoded(fixture).ljust(1024 * 1024 + 1)):
        result = run(directory, content)
        assert result.returncode == 1, result.stderr
        assert result.stdout == b""
        assert result.stderr == b"Invalid staged copy manifest (expected JSON, up to 1 MiB).\n"

    no_file_argument = run(directory, encoded(fixture), "some-path.json")
    assert no_file_argument.returncode == 2
    assert no_file_argument.stdout == b""
    assert not list(pathlib.Path(directory).iterdir()), "Preview created files in the working directory"

print("Staged plan CLI preview passed")
