import json

import copia_panel


def _panel(tmp_path):
    raiz = tmp_path / "panel"
    datos = raiz / "datos-tv"
    datos.mkdir(parents=True)
    (raiz / "ajustes.json").write_text(json.dumps({
        "usuario": "edu", "clave": "secreta",
        "realdebrid": {"token": "TOKEN-RD", "tmdb_key": "CLAVE-TMDB-X", "pelis": "/Pelis"},
        "tv": {"videos": "/mnt/nas/router/Videos/Youtube"},
    }))
    (datos / "channels.json").write_text(json.dumps({"canales": ["a"]}))
    return raiz, datos


def test_copia_sin_secretos_y_restauracion_los_conserva(tmp_path):
    raiz, datos = _panel(tmp_path)
    dest = tmp_path / "router"
    r = copia_panel.crear(dest, raiz, datos)
    assert r["ok"], r
    texto = (dest / r["archivo"]).read_text()
    assert "TOKEN-RD" not in texto and "secreta" not in texto and "CLAVE-TMDB-X" not in texto
    assert any("token" in e for e in r["excluidos"])

    # Panel nuevo: sin ajustes, pero con un token recién metido a mano.
    raiz2, datos2 = _panel(tmp_path / "nuevo")
    ajustes2 = json.loads((raiz2 / "ajustes.json").read_text())
    ajustes2["realdebrid"]["token"] = "TOKEN-NUEVO"
    ajustes2["tv"]["videos"] = "/otra"
    (raiz2 / "ajustes.json").write_text(json.dumps(ajustes2))

    r2 = copia_panel.restaurar(dest / r["archivo"], raiz2, datos2)
    assert r2["ok"], r2
    restaurado = json.loads((raiz2 / "ajustes.json").read_text())
    assert restaurado["tv"]["videos"] == "/mnt/nas/router/Videos/Youtube"
    assert restaurado["realdebrid"]["token"] == "TOKEN-NUEVO"
    assert json.loads((datos2 / "channels.json").read_text()) == {"canales": ["a"]}


def test_estado_y_rotacion(tmp_path):
    raiz, datos = _panel(tmp_path)
    dest = tmp_path / "router"
    assert copia_panel.estado(dest)["ok"] is False
    for _ in range(copia_panel.CONSERVAR + 3):
        assert copia_panel.crear(dest, raiz, datos)["ok"]
    est = copia_panel.estado(dest)
    assert est["ok"] and est["copias"] <= copia_panel.CONSERVAR
