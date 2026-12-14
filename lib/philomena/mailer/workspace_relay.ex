defmodule Philomena.Mailer.WorkspaceRelay do
  @moduledoc """
  Single-recipient archive mail through Workspace's IP-authorized relay.

  Mua.easy_send/5 treats STARTTLS as optional. Use the command API so a
  missing extension or failed handshake can never send a plaintext envelope.
  """

  use Swoosh.Adapter, required_deps: [mail: Mail, mua: Mua]

  @host "smtp-relay.gmail.com"
  @sender "fairbooru@snowpity.org"
  @timeout 10_000
  @tls [verify: :verify_peer, server_name_indication: ~c"smtp-relay.gmail.com"]
  @unavailable {:error, :relay_unavailable}

  @impl true
  def deliver(email, _config), do: submit(email, Mua)

  @doc "Verify TLS and the envelope sender without submitting a recipient or message."
  @spec verify!() :: :ok
  def verify! do
    with {:ok, _} <- Application.ensure_all_started(:ssl),
         {:ok, _} <- submit(:probe, Mua) do
      :ok
    else
      _ -> raise "Workspace relay verification failed"
    end
  end

  @doc false
  def submit(message, client) do
    with {:ok, payload} <- envelope(message),
         {:ok, socket, _banner} <- client.connect(:tcp, @host, 587, [], @timeout) do
      upgrade(client, socket, payload)
    else
      _ -> @unavailable
    end
  rescue
    # SMTP replies and rendering exceptions can contain the destination or link.
    _ -> @unavailable
  catch
    :exit, _ -> @unavailable
  end

  defp envelope(:probe), do: {:ok, :probe}

  defp envelope(%Swoosh.Email{from: {_, @sender}, to: [{_, to}], cc: [], bcc: []} = email) do
    if Regex.match?(~r/\A[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,64}\z/, to) and
         not String.contains?(email.subject, ["\r", "\n"]) and email.headers == %{} do
      mail = %{email | from: {"Fairbooru", @sender}, to: [{"", to}]}
      {:ok, {to, Swoosh.Adapters.Mua.render(mail)}}
    else
      :error
    end
  end

  defp envelope(_message), do: :error

  defp upgrade(client, socket, payload) do
    with {:ok, extensions} <- client.ehlo(socket, "snowpity.org", @timeout),
         true <- "STARTTLS" in extensions,
         {:ok, tls} <- client.starttls(socket, @host, @tls, @timeout) do
      send_envelope(client, tls, payload)
    else
      _ -> @unavailable
    end
  after
    client.close(socket)
  end

  defp send_envelope(client, tls, payload) do
    with {:ok, _} <- client.ehlo(tls, "snowpity.org", @timeout),
         :ok <- client.mail_from(tls, @sender, @timeout),
         :ok <- send_payload(client, tls, payload) do
      _ = client.quit(tls, @timeout)
      {:ok, %{}}
    else
      _ -> @unavailable
    end
  after
    client.close(tls)
  end

  defp send_payload(client, tls, :probe), do: client.rset(tls, @timeout)

  defp send_payload(client, tls, {recipient, rendered}) do
    with :ok <- client.rcpt_to(tls, recipient, @timeout),
         {:ok, _receipt} <- client.data(tls, rendered, @timeout) do
      :ok
    end
  end
end
