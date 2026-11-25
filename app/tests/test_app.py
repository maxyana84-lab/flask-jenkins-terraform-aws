import pytest

from app import create_app


@pytest.fixture
def client(monkeypatch):
    monkeypatch.setenv("APP_VERSION", "test-sha")
    app = create_app()
    app.config.update(TESTING=True)
    return app.test_client()


def test_index_returns_hello(client):
    response = client.get("/")
    assert response.status_code == 200
    assert response.get_data(as_text=True) == "Hello, DevOps!"


def test_echo_returns_same_json(client):
    payload = {"name": "devops", "items": [1, 2, 3], "nested": {"ok": True}}
    response = client.post("/echo", json=payload)
    assert response.status_code == 200
    assert response.get_json() == payload


def test_echo_accepts_json_list(client):
    response = client.post("/echo", json=[1, "two", None])
    assert response.status_code == 200
    assert response.get_json() == [1, "two", None]


def test_echo_rejects_invalid_json(client):
    response = client.post(
        "/echo", data="not json", content_type="application/json"
    )
    assert response.status_code == 400
    assert "error" in response.get_json()


def test_echo_rejects_missing_body(client):
    response = client.post("/echo")
    assert response.status_code == 400


def test_echo_get_not_allowed(client):
    assert client.get("/echo").status_code == 405


def test_health_reports_version(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.get_json() == {"status": "ok", "version": "test-sha"}
