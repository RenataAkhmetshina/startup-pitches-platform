import re
import secrets
import string
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.main import create_app
from app.security import check_password

ROOT = Path(__file__).resolve().parents[1]
TFVARS = ROOT / "infra" / "terraform.tfvars"
SECRETS_TF = ROOT / "infra" / "modules" / "secrets" / "main.tf"


def tfvar(name: str) -> str:
    match = re.search(rf'^\s*{name}\s*=\s*"?([^"\n]+)"?', TFVARS.read_text(), re.MULTILINE)
    assert match, f"{name} not found in {TFVARS}"
    return match.group(1).strip()


MIN_LEN = int(tfvar("password_min_length"))
REQUIRE_SYMBOL = tfvar("password_require_symbol") in ("true", "yes")


def test_variant_values():
    assert MIN_LEN == 13
    assert REQUIRE_SYMBOL is True


@pytest.mark.parametrize(
    "weak",
    [
        "Abcdefgh1234",
        "Abcdefgh12345",
        "abcdefgh123!x",
        "ABCDEFGH123!X",
        "Abcdefghijk!x",
        "p@ssw0rd",
    ],
)
def test_weak_passwords_rejected(weak):
    assert check_password(weak, MIN_LEN, REQUIRE_SYMBOL)["ok"] is False


def test_strong_password_accepted():
    assert check_password("Pitch-Deck#2026x", MIN_LEN, REQUIRE_SYMBOL)["ok"] is True


def test_generated_passwords_satisfy_policy():
    """Same character rules as random_password in infra/modules/secrets/main.tf."""
    specials = "!#%*-_=+?"
    alphabet = string.ascii_letters + string.digits + specials
    for _ in range(200):
        pw = "".join(secrets.choice(alphabet) for _ in range(24))
        pw = pw[:16] + "Aa1!" + "Bb2#"
        assert check_password(pw, MIN_LEN, REQUIRE_SYMBOL)["ok"], pw


def test_terraform_random_password_matches_policy():
    """Every random_password used for a DB role must be long enough and contain symbols."""
    tf = SECRETS_TF.read_text()
    blocks = re.findall(r'resource "random_password" "(\w+)" \{(.*?)\n\}', tf, re.DOTALL)
    assert blocks, "no random_password resources found"
    for name, body in blocks:
        length = int(re.search(r"length\s*=\s*(\d+)", body).group(1))
        assert length >= MIN_LEN, f"{name}: length {length} < {MIN_LEN}"
        if REQUIRE_SYMBOL and name != "k3s_token":
            assert re.search(r"special\s*=\s*true", body), f"{name}: special must be true"
            assert re.search(r"min_special\s*=\s*[1-9]", body), f"{name}: min_special must be >= 1"


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_KEY", "x" * 40)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("BUCKET", str(tmp_path / "uploads"))
    monkeypatch.setenv("APP_NAME", "Startup Pitches")
    monkeypatch.setenv("PASSWORD_MIN_LENGTH", str(MIN_LEN))
    monkeypatch.setenv("PASSWORD_REQUIRE_SYMBOL", "yes")
    with TestClient(create_app()) as c:
        yield c


def test_api_checker_uses_variant(client):
    r = client.post("/api/admin/check-password", json={"password": "Abcdefgh1234!"}).json()
    assert r["min_length"] == 13 and r["ok"] is True
    r = client.post("/api/admin/check-password", json={"password": "Abcdefgh123!"}).json()
    assert r["ok"] is False and r["rules"]["min_length"] is False


def test_attachment_url_local_backend(client):
    item_id = client.post("/api/items", json={"title": "Acme pitch"}).json()["id"]
    client.post(f"/api/items/{item_id}/attachment", files={"file": ("deck.pdf", b"%PDF", "application/pdf")})
    r = client.get(f"/api/items/{item_id}/attachment-url").json()
    assert r["url"] == f"/api/items/{item_id}/attachment"
    assert r["expires_in"] == 300


def test_presign_redirect(client, monkeypatch):
    """With S3 the download endpoint redirects to a short-lived presigned URL."""
    from app import storage as storage_mod

    item_id = client.post("/api/items", json={"title": "Beta pitch"}).json()["id"]
    client.post(f"/api/items/{item_id}/attachment", files={"file": ("a.txt", b"x", "text/plain")})
    monkeypatch.setattr(
        storage_mod.LocalStorage,
        "presign",
        lambda self, key, expires: f"https://s3.example/{key}?X-Amz-Expires={expires}",
    )
    r = client.get(f"/api/items/{item_id}/attachment", follow_redirects=False)
    assert r.status_code == 307
    assert "X-Amz-Expires=300" in r.headers["location"]


def test_trace_id_logged(client, caplog):
    caplog.set_level("INFO")
    client.get("/healthz", headers={"x-amzn-trace-id": "Root=1-abc-def"})
    assert any(getattr(rec, "trace_id", "") == "Root=1-abc-def" for rec in caplog.records)


def test_manifests_follow_variant():
    """HPA target, Traefik trusted CIDR and resource prefix in k8s/ match terraform.tfvars."""
    hpa = (ROOT / "k8s" / "app" / "50-hpa.yaml").read_text()
    target = int(re.search(r"averageUtilization:\s*(\d+)", hpa).group(1))
    assert target == int(tfvar("hpa_cpu_target")) == 70
    assert re.search(r"minReplicas:\s*([2-9])", hpa)
    assert tfvar("vpc_cidr") in (ROOT / "k8s" / "system" / "traefik-config.yaml").read_text()
    prefix = tfvar("project_prefix")
    assert prefix in (ROOT / "k8s" / "app" / "10-configmap.yaml").read_text()
    cm = (ROOT / "k8s" / "app" / "10-configmap.yaml").read_text()
    assert f'PASSWORD_MIN_LENGTH: "{MIN_LEN}"' in cm
