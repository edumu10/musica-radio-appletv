import reinicios
from reinicios import Vigilante, actualizar_app


def test_reinicio_corto_dispara_y_reposo_largo_no():
    v = Vigilante()
    assert not v.paso(True, 0)
    assert not v.paso(False, 10)
    assert not v.paso(False, 40)
    assert v.paso(True, 70)          # 60 s fuera: reinicio
    assert not v.paso(True, 80)
    assert not v.paso(False, 100)
    assert not v.paso(True, 105)     # 5 s: un parpadeo de la wifi
    assert not v.paso(False, 200)
    assert not v.paso(True, 200 + 3 * 3600)   # horas fuera: reposo/apagado


def test_sin_haberlo_visto_nunca_no_dispara():
    v = Vigilante()
    assert not v.paso(False, 0)
    assert not v.paso(True, 60)      # el panel arrancó con el Apple TV apagado


def _api(apps, installing=None):
    llamadas = []

    def api(metodo, ruta, cuerpo=None, timeout=60):
        llamadas.append((metodo, ruta, cuerpo))
        if ruta == '/api/apps/installing':
            return installing or []
        if ruta == '/api/sources/check':
            return apps
        return {'version': '0.9.0'}
    return api, llamadas


def _app(build, latest, **kw):
    return {'ID': 7, 'bundle_identifier': reinicios.BUNDLE, 'version': '0.8.1', 'password': 'x',
            'source': {'kind': 'github', 'filter': r'\.ipa$', 'build_id': build,
                       'latest_build_id': latest, **kw}}


def test_instala_si_hay_version_nueva():
    api, ll = _api([_app('150', '151')])
    assert 'instalando la versión 0.9.0' == actualizar_app(api)
    assert ll[-1] == ('POST', '/api/apps/7/source/update', {'build_id': '151', 'filter': r'\.ipa$'})


def test_no_instala_si_esta_al_dia_o_ocupado_o_sin_vincular():
    api, ll = _api([_app('150', '')])
    assert 'ya tiene la última versión' in actualizar_app(api)
    assert not any('source/update' in r for _, r, _ in ll)

    api, ll = _api([_app('150', '151')], installing=[{'ID': 3}])
    assert 'ya está instalando' in actualizar_app(api)
    assert len(ll) == 1

    sin = _app('', '')
    sin['source']['kind'] = ''
    api, _ = _api([sin])
    assert 'no está vinculada' in actualizar_app(api)

    api, _ = _api([])
    assert 'no tiene la app' in actualizar_app(api)


def test_al_arrancar_busca_actualizacion_una_vez(monkeypatch):
    import tv_api
    llamadas = []
    monkeypatch.setattr(tv_api, '_run_self_update',
                        lambda: (llamadas.append(1), tv_api._UPDATE.update(running=False)))
    monkeypatch.setattr(tv_api.os.path, 'exists', lambda p: True)
    tv_api._UPDATE.update(running=False)
    tv_api._update_on_boot(wait=0)
    assert llamadas == [1]
