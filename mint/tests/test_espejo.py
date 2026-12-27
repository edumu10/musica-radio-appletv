"""Copia espejo: el freno de borrados frena de verdad y no se borra lo que guarda la app."""
import io
import os
import shutil

import pytest

import ajustes
import copia_panel
import espejo
from trabajos import Trabajo

con_rsync = pytest.mark.skipif(os.name == 'nt' or not shutil.which('rsync'), reason='hace falta rsync')


@pytest.fixture()
def panel(tmp_path, monkeypatch):
    """Origen y destino en tmp, y las carpetas de la app dentro de tmp/router/Musica."""
    router = tmp_path / 'router'
    monkeypatch.setattr(ajustes, 'ARCHIVO', tmp_path / 'ajustes.json')
    monkeypatch.setenv('PANEL_BACKUP_DIR', str(router / 'Copias'))
    for clave, ruta in (('VIDEOS', 'Videos/Youtube'), ('MUSICA_YOUTUBE', 'Musica/YouTube'),
                        ('PODCASTS', 'Musica/Podcasts')):
        monkeypatch.setenv('TV_' + clave, str(router / ruta))
    origen, destino = tmp_path / 'musica', router / 'MUSICA'
    origen.mkdir()
    destino.mkdir(parents=True)
    (origen / 'cancion.mp3').write_text('a')
    return origen, destino


def _copiar(origen, destino, maximo=1000, simulacion=False):
    # Sin la letra de unidad, para que en Windows también empiecen por /
    origen, destino = (p.as_posix()[len(p.drive):] for p in (origen, destino))
    copia = {'nombre': 'Música', 'origen': origen, 'destino': destino}
    return espejo.copiar(Trabajo('espejo'), copia, {'excluir': [], 'max_borrados': maximo}, simulacion)


class _Rsync:
    """rsync de mentira: apunta los comandos y «borra» los archivos que se le digan."""

    def __init__(self, monkeypatch, borrados, code=0):
        self.cmds = []
        self.salida = b''.join(b'*deleting   viejo%d.mp3\n' % n for n in range(borrados))
        self.code = code
        monkeypatch.setattr(espejo.subprocess, 'Popen', self._popen)
        monkeypatch.setattr(espejo.shutil, 'which', lambda _h: '/usr/bin/rsync')

    def _popen(self, cmd, **_kw):
        self.cmds.append(cmd)
        yo = self

        class P:
            stdout = io.BytesIO(yo.salida)
            terminate = staticmethod(lambda: None)
            wait = staticmethod(lambda: yo.code)
        return P()


def test_pasarse_del_limite_no_ejecuta_la_copia(panel, monkeypatch):
    rsync = _Rsync(monkeypatch, borrados=4)
    final = _copiar(*panel, maximo=3)
    assert 'PARADO' in final and '4' in final
    assert len(rsync.cmds) == 1 and '--dry-run' in rsync.cmds[0]


def test_si_falla_la_comprobacion_no_se_copia(panel, monkeypatch):
    rsync = _Rsync(monkeypatch, borrados=0, code=23)
    assert 'no se ha cambiado nada' in _copiar(*panel)
    assert len(rsync.cmds) == 1


def test_dentro_del_limite_copia_con_segundo_freno(panel, monkeypatch):
    rsync = _Rsync(monkeypatch, borrados=3)
    assert 'copia terminada' in _copiar(*panel, maximo=3)
    assert len(rsync.cmds) == 2
    assert '--dry-run' not in rsync.cmds[1] and '--max-delete=3' in rsync.cmds[1]


def test_contar_borrados_ignora_el_progreso(monkeypatch):
    rsync = _Rsync(monkeypatch, borrados=0)
    rsync.salida = b'   0  0%  0kB/s 0:00:00\r*deleting   a.mp3\n>f+++++++++ b.mp3\n*deleting   c/\n'
    assert espejo._contar_borrados(Trabajo('espejo'), ['rsync']) == (2, 0)


def test_la_simulacion_no_lleva_limite():
    cmd = espejo.comando('/o', '/d', [], 5, True)
    assert '--dry-run' in cmd and not any(c.startswith('--max-delete') for c in cmd)


def test_reglas_aunque_cambien_las_mayusculas(tmp_path):
    reglas = espejo.reglas_proteccion(tmp_path / 'MUSICA', [
        tmp_path / 'Musica' / 'A1', tmp_path / 'Musica' / 'x' / '2', tmp_path / 'Videos'])
    assert reglas == ['P /[aA]1/***', 'P /[xX]/', 'P /[xX]/2/***']


def test_patron_escapa_comodines():
    assert espejo._patron('[1]*?ñ') == '\\[1\\]\\*\\?ñ'


def test_carpetas_de_la_app_incluye_podcasts_y_copias(panel):
    rutas = espejo.carpetas_de_la_app()
    assert copia_panel.destino() in rutas
    assert any(r.name == 'Podcasts' for r in rutas)


def test_destino_en_una_carpeta_de_la_app_se_rechaza(panel, monkeypatch):
    origen, destino = panel
    rsync = _Rsync(monkeypatch, borrados=0)
    for d in ('Podcasts', 'Podcasts/uno'):
        assert 'las borraría' in _copiar(origen, destino.parent / 'Musica' / d)
    assert rsync.cmds == []


# --------------------------------------------------------------------------- con rsync de verdad


@con_rsync
def test_rsync_real_no_borra_nada_si_se_pasa(panel):
    origen, destino = panel
    for n in range(5):
        (destino / f'viejo{n}.mp3').write_text('x')
    assert 'PARADO' in _copiar(origen, destino, maximo=3)
    assert len(list(destino.iterdir())) == 5  # ni borra ni copia
    assert 'copia terminada' in _copiar(origen, destino, maximo=5)
    assert [p.name for p in destino.iterdir()] == ['cancion.mp3']


@con_rsync
def test_rsync_real_respeta_podcasts_y_youtube(panel):
    origen, destino = panel
    (destino / 'Podcasts' / 'uno').mkdir(parents=True)
    (destino / 'Podcasts' / 'uno' / 'ep.mp3').write_text('x')
    (destino / 'YouTube').mkdir()
    (destino / 'YouTube' / 'v.mp3').write_text('x')
    (destino / 'borrar.mp3').write_text('x')
    (origen / 'YouTube').mkdir()  # aunque el origen tenga una carpeta con el mismo nombre
    (origen / 'YouTube' / 'nuevo.mp3').write_text('x')
    assert 'copia terminada' in _copiar(origen, destino)
    assert (destino / 'Podcasts' / 'uno' / 'ep.mp3').exists()
    assert (destino / 'YouTube' / 'v.mp3').exists()
    assert (destino / 'YouTube' / 'nuevo.mp3').exists()
    assert (destino / 'cancion.mp3').exists()
    assert not (destino / 'borrar.mp3').exists()
