def test_skills_pages_are_mounted_and_need_a_login(client):
    response = client.get("/skills/")
    assert response.status_code == 302
    assert response.url.startswith("/admin/login/")
