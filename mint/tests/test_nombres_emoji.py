"""Los nombres con emojis se limpian al copiar al disco del router, que los rechaza."""
import errno
from pathlib import Path

import youtube

CARPETA = 'TAI CHI ONLINE： aprende'
CON_EMOJI = CARPETA + ' - S01E029 - CLASE 29 ｜ Sesión con una silla 🪑'
SIN_EMOJI = CARPETA + ' - S01E029 - CLASE 29 ｜ Sesión con una silla'
EXTENSIONES = ('.mp4', '.es.srt', '.jpg', '.description')


class Registro:
    def log(self, msg):
        pass

    def poner(self, **kw):
        pass


def test_sin_emojis_no_se_toca():
    rel = Path(CARPETA) / 'Season 01' / 'Año  nuevo ｜ canción.es.srt'
    assert youtube.nombre_destino(rel) == rel


def test_solo_emojis_no_queda_vacio():
    assert youtube.nombre_destino(Path('🙌🏻') / 'a.mp4') == Path('_') / 'a.mp4'


def test_pendientes_con_emoji_llegan_al_destino(tmp_path, monkeypatch):
    temp, dest = tmp_path / 'temp', tmp_path / 'nas'
    monkeypatch.setattr(youtube, 'TEMP_DIR', temp)
    monkeypatch.setattr(youtube, 'LISTOS', temp / 'terminados')
    monkeypatch.setattr(youtube.time, 'sleep', lambda s: None)
    origen = temp / 'terminados' / CARPETA / 'Season 01'
    origen.mkdir(parents=True)
    dest.mkdir()
    for ext in EXTENSIONES:
        (origen / (CON_EMOJI + ext)).write_text(ext, encoding='utf-8')
    copiar = youtube._copiar_por_trozos

    def router(o, tmp, *resto):
        if any(ord(c) > 0xFFFF for c in str(tmp)):
            raise OSError(errno.EINVAL, 'Invalid argument')
        return copiar(o, tmp, *resto)

    monkeypatch.setattr(youtube, '_copiar_por_trozos', router)
    assert youtube.recuperar_pendientes(Registro(), dest) == (4, 0)
    assert {p.name for p in (dest / CARPETA / 'Season 01').iterdir()} == {SIN_EMOJI + e for e in EXTENSIONES}
