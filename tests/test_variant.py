import secrets

from app.security import check_password


def test_mentor_policy():
    assert not check_password("Aa1!" + "b" * 9, 14)["ok"]
    assert not check_password("Aa1" + "b" * 11, 14)["ok"]
    assert check_password("Aa1!" + "b" * 10, 14)["ok"]
    assert check_password("Ab9!" + secrets.token_hex(22), 14)["ok"]


def test_s3_redirect(tmp_path, monkeypatch):
    from fastapi.testclient import TestClient

    from app.main import create_app

    class Bucket:
        def __init__(self):
            self.client = self

        def put(self, key, data, content_type):
            self.key = key

        def generate_presigned_url(self, action, Params, ExpiresIn):
            assert action == "get_object"
            assert Params == {"Bucket": "example", "Key": self.key}
            assert ExpiresIn == 60
            return "https://example.invalid/temporary"

    monkeypatch.setenv("SECRET_KEY", secrets.token_hex(32))
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("BUCKET", "example")
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setattr("app.main.make_storage", lambda *args: Bucket())
    with TestClient(create_app()) as c:
        item = c.post("/api/items", json={"title": "Mentor"}).json()
        endpoint = f"/api/items/{item['id']}/attachment"
        assert c.post(endpoint, files={"file": ("profile.txt", b"mentor")}).status_code == 200
        response = c.get(endpoint, follow_redirects=False)
        assert response.status_code == 307
        assert response.headers["location"] == "https://example.invalid/temporary"
