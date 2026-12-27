"""El NAS caído se explica por carpeta, sin romper la página de Ajustes."""
import errno
import os
from pathlib import Path

import pytest

import carpetas


@pytest.fixture
def nas_caido(monkeypatch):
    """Como un montaje caído: mirar dentro lanza OSError en vez de decir que no existe."""
    codigo = {'errno': errno.ENODEV}
    real = Path.exists

    def exists(self, *a, **k):
        if 'nas-de-prueba' in self.parts:
            raise OSError(codigo['errno'], os.strerror(codigo['errno']))
        return real(self, *a, **k)
    monkeypatch.setattr(Path, 'exists', exists)
    return codigo


@pytest.mark.parametrize('numero', [errno.ENODEV, errno.EIO, errno.EHOSTUNREACH])
def test_montaje_caido_dice_que_no_responde(nas_caido, numero):
    nas_caido['errno'] = numero
    for problema in (carpetas.problema_lectura('/mnt/nas/nas-de-prueba/Musica'),
                     carpetas.nas_sin_montar(Path('/mnt/nas/nas-de-prueba/Musica')),
                     carpetas.problema_escritura(Path('/mnt/nas/nas-de-prueba/Musica').absolute())):
        assert 'no responde' in problema and 'mount -a' in problema


def test_sin_permiso_no_manda_a_montar(nas_caido):
    nas_caido['errno'] = errno.EACCES
    problema = carpetas.problema_lectura('/mnt/nas/nas-de-prueba/Musica')
    assert 'permiso' in problema and 'mount' not in problema


def test_fuera_del_nas_tampoco_revienta(nas_caido, tmp_path):
    assert 'no responde' in carpetas.problema_lectura(tmp_path / 'nas-de-prueba')


def test_una_caida_no_tapa_a_las_demas(nas_caido, tmp_path):
    assert carpetas.problema_lectura(str(tmp_path)) is None
    assert carpetas.problema_lectura('') == 'sin elegir'
    assert 'no existe' in carpetas.problema_lectura(tmp_path / 'nueva')


def test_si_no_se_puede_ni_resolver_la_ruta(monkeypatch):
    def resolve(self, *a, **k):
        raise OSError(errno.EIO, os.strerror(errno.EIO))
    monkeypatch.setattr(Path, 'resolve', resolve)
    assert 'no responde' in carpetas.problema_lectura('/mnt/nas/nas-de-prueba')
