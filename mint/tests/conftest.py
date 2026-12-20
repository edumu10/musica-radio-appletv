import os
import sys
import tempfile

# Nunca leer ni escribir los datos reales del panel en los tests.
os.environ.setdefault('YTDL_DATA', tempfile.mkdtemp(prefix='ytdl-test-data-'))
os.environ.setdefault('REMUX_CACHE_DIR', tempfile.mkdtemp(prefix='ytdl-test-cache-'))

# tv_api.py y el resto del panel están en la carpeta de arriba (mint/).
_here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(_here))
