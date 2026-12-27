# Run once in a disposable Compose app container with its synthetic defaults.
# Config.Reader loads the release settings without starting any applications.
ExUnit.start()

defmodule AzureRuntimeTest do
  use ExUnit.Case, async: false

  setup_all do
    File.mkdir!("/run/fairbooru-storage")
    File.write!("/run/fairbooru-storage/identity", String.duplicate("a", 20))
    File.write!("/run/fairbooru-storage/credential", String.duplicate("b", 64))
    :ok
  end

  setup do
    previous = System.get_env()

    on_exit(fn ->
      for key <- Map.keys(System.get_env()) -- Map.keys(previous), do: System.delete_env(key)
      System.put_env(previous)
    end)

    System.put_env(%{
      "PORT" => "4000",
      "SECRET_KEY_BASE" => String.duplicate("a", 64),
      "GOOGLE_WORKSPACE_CLIENT_SECRET" => "synthetic-client-secret",
      "FAIRBOORU_JANNY_TOKEN" => "synthetic-token"
    })
  end

  defp configure(target) do
    for line <- File.stream!("docker/azure/#{target}.env.example") do
      [name, value] = line |> String.trim() |> String.split("=", parts: 2)
      System.put_env(name, value)
    end

    System.put_env("GOOGLE_WORKSPACE_CLIENT_ID", "synthetic.apps.googleusercontent.com")
    System.put_env("FAIRBOORU_OBJECT_PREFIX", "fairbooru-#{target}")
  end

  defp configure_development do
    configure("dev")

    System.put_env(%{
      "FAIRBOORU_LOCAL_STORAGE" => "true",
      "S3_HOST" => "store",
      "S3_SCHEME" => "http",
      "S3_REGION" => "us-east-1",
      "S3_PORT" => "8080",
      "S3_BUCKET" => "fairbooru"
    })
  end

  defp release, do: Config.Reader.read!("config/runtime.exs", env: :prod)

  defp rejects(overrides) do
    for {key, bad_value} <- overrides do
      old = System.get_env(key)
      System.put_env(key, bad_value)
      assert_raise RuntimeError, &release/0
      if old, do: System.put_env(key, old), else: System.delete_env(key)
    end
  end

  test "development needs its private overlay and grants leads without mail" do
    configure("dev")
    assert_raise RuntimeError, &release/0
    configure_development()
    config = release()
    app = config[:philomena]
    assert app[:art_leads]
    refute app[:art_access]
    assert app[Philomena.Workspace][:hosted_domains] == ~w(snowpity.org marefair.org)
    assert app[Philomena.Mailer][:relay] == "mail.invalid"
    assert app[:s3_primary_options][:access_key_id] == String.duplicate("a", 20)
    assert app[:s3_object_prefix] == "fairbooru-dev"
    assert config[:exq][:queues] == []

    rejects(%{
      "FAIRBOORU_OBJECT_PREFIX" => "fairbooru-prod",
      "S3_HOST" => "other",
      "FAIRBOORU_AZURE_ENVIRONMENT" => "production",
      "FAIRBOORU_ART_LEADS" => "false",
      "FAIRBOORU_JANNY_ORIGIN" => "https://other.example",
      "FAIRBOORU_JANNY_TOKEN" => "",
      "GOOGLE_WORKSPACE_HOSTED_DOMAINS" => "example.org",
      "GOOGLE_WORKSPACE_REDIRECT_URI" => "https://fairbooru.org/auth/google/callback",
      "GOOGLE_WORKSPACE_CLIENT_ID" => "replace-me.apps.googleusercontent.com",
      "SMTP_RELAY" => "other.example",
      "FAIRBOORU_WORKSPACE_RELAY" => "true",
      "FAIRBOORU_ART_ACCESS" => "true"
    })
  end

  test "production requires a separate provider and active leads while mail stays closed" do
    configure("prod")
    assert_raise RuntimeError, ~r/HTTPS object storage/, &release/0

    System.put_env(%{
      "S3_HOST" => String.duplicate("a", 32) <> ".r2.cloudflarestorage.com",
      "S3_BUCKET" => "fairbooru",
      "START_WORKER" => "true"
    })

    config = release()
    app = config[:philomena]
    assert app[:s3_object_prefix] == "fairbooru-prod"
    assert app[:art_leads]
    refute app[:art_access]
    assert app[Philomena.Workspace][:hosted_domains] == ~w(snowpity.org marefair.org)
    assert app[Philomena.Mailer][:relay] == "mail.invalid"
    assert {"images", 1} in config[:exq][:queues]

    rejects(%{
      "FAIRBOORU_AZURE_ENVIRONMENT" => "development",
      "FAIRBOORU_LOCAL_STORAGE" => "true",
      "FAIRBOORU_ART_LEADS" => "false",
      "GOOGLE_WORKSPACE_HOSTED_DOMAINS" => "snowpity.org,untrusted.example.test",
      "FAIRBOORU_OBJECT_PREFIX" => "fairbooru-dev",
      "S3_HOST" => "store",
      "S3_PORT" => "8080",
      "S3_SCHEME" => "http",
      "S3_BUCKET" => "disabled",
      "ALT_S3_BUCKET" => "other",
      "AWS_ACCESS_KEY_ID" => "disabled",
      "AWS_SECRET_ACCESS_KEY" => "",
      "SMTP_RELAY" => "smtp-relay.gmail.com"
    })

    System.put_env(%{
      "FAIRBOORU_ART_ACCESS" => "true",
      "FAIRBOORU_WORKSPACE_RELAY" => "true",
      "SMTP_RELAY" => "smtp-relay.gmail.com"
    })

    enabled = release()[:philomena]
    assert enabled[:art_access]
    assert enabled[Philomena.Workspace][:hosted_domains] == ~w(snowpity.org marefair.org)
    assert enabled[Philomena.Mailer][:adapter] == Philomena.Mailer.WorkspaceRelay
    rejects(%{"SMTP_PORT" => "25", "SMTP_PASSWORD" => "synthetic"})
  end

  test "Unraid keeps its existing development lead staging" do
    configure_development()
    System.delete_env("FAIRBOORU_AZURE_ENVIRONMENT")
    System.delete_env("FAIRBOORU_ART_LEADS")
    assert release()[:philomena][:art_leads]
    System.put_env("FAIRBOORU_LOCAL_STORAGE", "false")
    refute release()[:philomena][:art_leads]
  end

  test "non-Azure deployments use only their configured Workspace domains" do
    configure_development()
    System.delete_env("FAIRBOORU_AZURE_ENVIRONMENT")
    System.delete_env("FAIRBOORU_ART_LEADS")
    System.put_env("GOOGLE_WORKSPACE_HOSTED_DOMAINS", "one.example.test,two.example.test")

    assert release()[:philomena][Philomena.Workspace][:hosted_domains] ==
             ~w(one.example.test two.example.test)
  end
end
