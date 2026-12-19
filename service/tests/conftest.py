import os
import sys
import tempfile

# Nunca leer la config real (/data con credenciales) en tests.
os.environ.setdefault('YTDL_DATA', tempfile.mkdtemp(prefix='ytdl-test-data-'))
os.environ.setdefault('REMUX_CACHE_DIR', tempfile.mkdtemp(prefix='ytdl-test-cache-'))

# app.py puede estar en /app.py (contenedor), en la raíz del stack (../app.py)
# o en /opt/stacks/ytdl/app.py (LXC).
_here = os.path.dirname(os.path.abspath(__file__))
for _cand in ('/', os.path.dirname(_here), '/opt/stacks/ytdl'):
    if os.path.exists(os.path.join(_cand, 'app.py')) and _cand not in sys.path:
        sys.path.insert(0, _cand)
        break
