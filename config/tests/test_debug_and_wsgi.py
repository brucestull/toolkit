import importlib
import sys

import pytest

from django.core.handlers.wsgi import WSGIHandler
from django.urls import Resolver404
from django.urls import clear_url_caches
from django.urls import resolve
from environs import EnvError

from config import settings as settings_module
from config import urls as urls_module


def _reload_settings(monkeypatch, debug, secret_key="test-key"):
    monkeypatch.setenv("DJANGO_DEBUG", debug)
    if secret_key is None:
        monkeypatch.delenv("SECRET_KEY", raising=False)
    else:
        monkeypatch.setenv("SECRET_KEY", secret_key)
    return importlib.reload(settings_module)


@pytest.fixture
def restore_modules():
    """Put the settings and URL modules back the way the other tests expect them."""
    yield
    importlib.reload(settings_module)
    importlib.reload(urls_module)
    clear_url_caches()


def test_debug_prints_email_to_the_console(monkeypatch, restore_modules):
    with monkeypatch.context() as patch:
        module = _reload_settings(patch, "true")
        assert module.DEBUG is True
        assert module.EMAIL_BACKEND == "django.core.mail.backends.console.EmailBackend"


def test_production_reads_the_mail_server_from_email_url(monkeypatch, restore_modules):
    with monkeypatch.context() as patch:
        patch.setenv("EMAIL_URL", "smtp://user:secret@mail.example.invalid:587")
        module = _reload_settings(patch, "false")
        assert module.DEBUG is False
        assert module.EMAIL_HOST == "mail.example.invalid"
        assert module.EMAIL_PORT == 587


def test_production_uses_its_own_secret_key(monkeypatch, restore_modules):
    with monkeypatch.context() as patch:
        assert _reload_settings(patch, "false", secret_key="only-for-this-site").SECRET_KEY == "only-for-this-site"


def test_production_refuses_to_start_without_a_secret_key(monkeypatch, restore_modules):
    with monkeypatch.context() as patch:
        with pytest.raises(EnvError, match="SECRET_KEY"):
            _reload_settings(patch, "false", secret_key=None)


def test_debug_works_without_a_secret_key(monkeypatch, restore_modules):
    with monkeypatch.context() as patch:
        assert _reload_settings(patch, "true", secret_key=None).SECRET_KEY.startswith("django-insecure-")


def test_debug_adds_the_live_reload_pages(settings, restore_modules):
    settings.DEBUG = True
    importlib.reload(urls_module)
    clear_url_caches()
    assert resolve("/__reload__/events/")
    assert resolve("/media/photo.jpg")


def test_production_has_no_live_reload_pages(settings, restore_modules):
    settings.DEBUG = False
    importlib.reload(urls_module)
    clear_url_caches()
    for path in ("/__reload__/events/", "/media/photo.jpg"):
        with pytest.raises(Resolver404):
            resolve(path)


def test_wsgi_application_starts(monkeypatch):
    monkeypatch.delitem(sys.modules, "config.wsgi", raising=False)
    module = importlib.import_module("config.wsgi")
    assert isinstance(module.application, WSGIHandler)
