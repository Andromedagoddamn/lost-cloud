"""Keep app-import initialization away from the user's actual archive."""

import atexit
import os
from tempfile import TemporaryDirectory

_import_data = TemporaryDirectory(prefix="lostcloud-pytest-")
os.environ["LOSTCLOUD_DATA"] = _import_data.name
atexit.register(_import_data.cleanup)
