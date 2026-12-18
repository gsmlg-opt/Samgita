defmodule SamgitaWeb.ProxySettingsLiveTest do
  use SamgitaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias Samgita.Proxies

  test "add, edit, apply to GitHub, return to Direct and delete a proxy", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings?section=proxies")
    assert has_element?(view, "#settings-section-proxies[aria-current='page']", "Proxies")
    assert has_element?(view, "#proxies-empty")

    view
    |> form("#proxy-form",
      proxy: %{name: "Office", scheme: "http", host: "proxy.example", port: "8080"}
    )
    |> render_submit()

    [proxy] = Proxies.list_proxies()
    assert has_element?(view, "#proxy-#{proxy.id}", "Office")
    assert has_element?(view, "#proxy-#{proxy.id}", "http://proxy.example:8080")
    assert has_element?(view, "#outbound-proxies-notice", "Proxy saved.")

    view |> element("#proxy-#{proxy.id} button[phx-click='edit']") |> render_click()

    view
    |> form("#proxy-form",
      proxy: %{name: "Office updated", scheme: "https", host: "secure.example", port: "8443"}
    )
    |> render_submit()

    [updated] = Proxies.list_proxies()
    assert updated.id == proxy.id
    assert updated.name == "Office updated"
    assert has_element?(view, "#proxy-#{proxy.id}", "https://secure.example:8443")

    view |> element("#settings-section-github") |> render_click()
    assert_patch(view, ~p"/settings?section=github")
    assert has_element?(view, "#github-proxy-applied", "Direct")
    assert has_element?(view, "#github-pat-form")

    view |> form("#github-proxy-form", github: %{proxy_id: proxy.id}) |> render_submit()
    assert Proxies.github_proxy().id == proxy.id
    assert has_element?(view, "#github-proxy-applied", "Office updated")
    assert has_element?(view, "#github-proxy-notice", "GitHub proxy saved.")

    view |> element("#github-proxy a[href='/settings?section=proxies']") |> render_click()
    assert_patch(view, ~p"/settings?section=proxies")
    assert has_element?(view, "#proxy-#{proxy.id}", "Used by GitHub")
    assert has_element?(view, "#proxy-#{proxy.id} button[phx-click='delete'][disabled]")

    view |> element("#settings-section-github") |> render_click()
    view |> form("#github-proxy-form", github: %{proxy_id: ""}) |> render_submit()
    assert is_nil(Proxies.github_proxy())
    assert has_element?(view, "#github-proxy-applied", "Direct")

    view |> element("#settings-section-proxies") |> render_click()
    view |> element("#proxy-#{proxy.id} button[phx-click='delete']") |> render_click()
    assert Proxies.list_proxies() == []
    assert has_element?(view, "#proxies-empty")
    assert has_element?(view, "#outbound-proxies-notice", "Proxy deleted.")
  end

  test "proxy validation remains visible and retains entered values", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings?section=proxies")

    view
    |> form("#proxy-form",
      proxy: %{name: "Office", scheme: "http", host: "proxy.example", port: "0"}
    )
    |> render_submit()

    assert Proxies.list_proxies() == []
    assert has_element?(view, "#proxy_port[aria-invalid='true']")
    assert has_element?(view, "#proxy_name[value='Office']")
    assert has_element?(view, "#proxy_host[value='proxy.example']")
  end
end
