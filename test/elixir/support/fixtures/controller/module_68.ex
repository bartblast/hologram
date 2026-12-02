# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module68 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module68"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def init(_params, _component, server) do
    server
    |> put_response_header("cache-control", "max-age=60")
    |> put_response_header("content-digest", "sha-256=:abc=:")
    |> put_response_header("content-disposition", "attachment")
    |> put_response_header("content-encoding", "gzip")
    |> put_response_header("content-language", "pl")
    |> put_response_header("content-length", "123")
    |> put_response_header("content-location", "/my-location")
    |> put_response_header("content-md5", "abc==")
    |> put_response_header("content-range", "bytes 0-1/2")
    |> put_response_header("content-security-policy", "default-src 'none'")
    |> put_response_header("content-security-policy-report-only", "default-src 'self'")
    |> put_response_header("content-type", "text/csv")
    |> put_response_header("etag", "\"my-etag\"")
    |> put_response_header("last-modified", "Wed, 21 Oct 2015 07:28:00 GMT")
    |> put_response_header("location", "/my-path")
    |> put_response_header("repr-digest", "sha-256=:abc=:")
    |> put_response_header("x-my-header", "my_value")
    |> put_status(:forbidden)
  end

  @impl Page
  def template do
    ~HOLO"Module68"
  end
end
