from django.conf import settings


def test_django_trusts_the_https_header_from_traefik(rf):
    assert rf.get("/", HTTP_X_FORWARDED_PROTO="https").is_secure()
    assert not rf.get("/").is_secure()


def test_cookies_follow_the_secure_cookies_setting():
    assert settings.CSRF_COOKIE_SECURE == settings.SESSION_COOKIE_SECURE
