import os
import tv_api as svc

def test_duplicado_por_titulo_normalizado(tmp_path, monkeypatch):
    canal = tmp_path / "Canal" / "Season 2026"
    canal.mkdir(parents=True)
    (canal / "Canal - 2026-01-01 - La Canción del Verano.mp4").write_bytes(b"x")
    monkeypatch.setenv("TV_VIDEOS", str(tmp_path))
    assert svc.find_duplicate("", "¡La cancion del verano!") is not None
    assert svc.find_duplicate("", "Otro vídeo distinto") is None

def test_duplicado_por_id(tmp_path, monkeypatch):
    (tmp_path / "video-abc123XYZ.mp4").write_bytes(b"x")
    monkeypatch.setenv("TV_VIDEOS", str(tmp_path))
    assert svc.find_duplicate("abc123XYZ", "") is not None

def test_download_avisa_duplicado_y_force_descarga(tmp_path, monkeypatch):
    (tmp_path / "Canal - Mi Vídeo Largo.mp4").write_bytes(b"x")
    monkeypatch.setenv("TV_VIDEOS", str(tmp_path))
    monkeypatch.setattr(svc, "queue_youtube",
                        lambda *a, **k: {"id": "j1", "status": "en cola"})
    c = svc.app.test_client()
    r = c.post("/api/download", json={"id": "xyz", "title": "Mi video largo"})
    assert r.status_code == 409 and r.get_json()["duplicate"] is True
    r = c.post("/api/download", json={"id": "xyz", "title": "Mi video largo",
                                      "force": True})
    assert r.status_code == 200
