"""Exercise the artifact and evidence identity gate using isolated synthetic files."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class IdentityTest(unittest.TestCase):
    def test_changed_record_or_artifact_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            app = root / "Test.app"
            binary = app / "Contents/MacOS/Purlory"
            binary.parent.mkdir(parents=True)
            binary.write_bytes(b"test")
            evidence = root / "record.json"
            command = [sys.executable, str(Path(__file__).with_name("stitch-candidate.py"))]
            subprocess.run(command + ["record", str(app), str(evidence)], check=True)
            verify = command + ["verify", str(app), str(evidence)]
            subprocess.run(verify, check=True)
            original = evidence.read_bytes()
            modified = json.loads(original)
            modified["files"]["Contents/MacOS/Purlory"] = "0" * 64
            evidence.write_text(json.dumps(modified))
            self.assertNotEqual(subprocess.run(verify, capture_output=True).returncode, 0)
            evidence.write_bytes(original)
            binary.write_bytes(b"rebuilt")
            self.assertNotEqual(subprocess.run(verify, capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
