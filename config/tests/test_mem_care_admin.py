import pytest

from dj_mem_care.models import Confabulation
from django.urls import reverse


@pytest.mark.django_db
def test_the_admin_list_of_confabulations_opens(admin_client):
    Confabulation.objects.create(text="I have to feed the dog.")

    response = admin_client.get(reverse("admin:dj_mem_care_confabulation_changelist"))

    assert response.status_code == 200
    assert "Memory Care" in response.text
    assert "I have to feed the dog." in response.text
