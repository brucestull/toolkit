import pytest

from dj_warcraft.models import Character
from django.urls import reverse


def test_warcraft_pages_are_mounted_and_need_a_login(client):
    response = client.get("/warcraft/")
    assert response.status_code == 302
    assert response.url.startswith("/admin/login/")


@pytest.mark.django_db
def test_the_dashboard_and_admin_list_show_my_character(admin_client, admin_user):
    Character.objects.create(owner=admin_user, name="Testhero", wow_class="mage", race="human", level=1)

    for url in ["/warcraft/", reverse("admin:dj_warcraft_character_changelist")]:
        response = admin_client.get(url)
        assert response.status_code == 200
        assert "Testhero" in response.text
