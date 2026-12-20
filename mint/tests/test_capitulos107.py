"""Capítulos de YouTube (v1.0.7): endpoint y parseo de descripción."""
import pytest

import tv_api as svc


@pytest.fixture()
def client():
    svc.app.config.update(TESTING=True)
    return svc.app.test_client()


def test_chapters_from_description():
    desc = "Hola\n0:00 Intro\n1:23 - El tema\n[12:34] Cierre\n"
    chapters = svc._chapters_from_description(desc)
    assert [c["title"] for c in chapters] == ["Intro", "El tema", "Cierre"]
    assert chapters[2]["start"] == 754


def test_chapters_from_description_sin_inicio_no_vale():
    assert svc._chapters_from_description("5:00 Tarde\n9:00 Más") == []


def test_normalize_chapters():
    raw = [{"start": 0, "title": ""}, {"start": 3, "title": "Pegado"},
           {"start": 60, "title": "Dos"}, {"start": 9999, "title": "Fuera"}]
    out = svc._normalize_chapters(raw, duration=600)
    assert [c["title"] for c in out] == ["Capítulo 1", "Dos"]


def test_endpoint_chapters(client, monkeypatch):
    class FakeYDL:
        def __enter__(self): return self
        def __exit__(self, *a): pass
        def extract_info(self, url, download=False):
            return {"duration": 600,
                    "chapters": [{"start_time": 0, "title": "Intro"},
                                 {"start_time": 120, "title": "Tema"}],
                    "description": ""}
    monkeypatch.setattr(svc, "_ydl", lambda opts: FakeYDL())
    svc.YT_CHAPTERS_CACHE.clear()
    r = client.get("/api/youtube/chapters/abc123")
    assert r.status_code == 200
    assert [c["title"] for c in r.get_json()["chapters"]] == ["Intro", "Tema"]
