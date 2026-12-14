defmodule Philomena.Mailer.WorkspaceRelayTest do
  use ExUnit.Case, async: true

  alias Philomena.Mailer.WorkspaceRelay
  alias Swoosh.Email

  defmodule SMTP do
    def connect(:tcp, "smtp-relay.gmail.com", 587, [], _timeout) do
      send(self(), :connected)
      {:ok, :plain, "test relay"}
    end

    def ehlo(:plain, "snowpity.org", _timeout) do
      {:ok, Process.get(:extensions, ["STARTTLS"])}
    end

    def ehlo(:verified, "snowpity.org", _timeout) do
      send(self(), :secure_ehlo)
      {:ok, []}
    end

    def starttls(:plain, host, options, _timeout) do
      send(self(), {:upgrade, host, options})
      Process.get(:handshake, {:ok, :verified})
    end

    def mail_from(socket, sender, _timeout) do
      send(self(), {:sender, socket, sender})
      :ok
    end

    def rcpt_to(socket, address, _timeout) do
      send(self(), {:recipient, socket, address})
      :ok
    end

    def data(socket, message, _timeout) do
      send(self(), {:data, socket, IO.iodata_to_binary(message)})
      Process.get(:receipt, {:ok, "private receipt"})
    end

    def rset(:verified, _timeout) do
      send(self(), :reset)
      :ok
    end

    def quit(:verified, _timeout), do: :ok
    def close(socket), do: send(self(), {:closed, socket})
  end

  defp message do
    Email.new(
      from: {"Fairbooru", "fairbooru@snowpity.org"},
      to: "volunteer@example.test",
      subject: "Synthetic notification",
      text_body: "Synthetic invitation"
    )
  end

  test "only a verified session can send one message, without SMTP authentication" do
    assert {:ok, %{}} = WorkspaceRelay.submit(message(), SMTP)
    assert_received {:upgrade, "smtp-relay.gmail.com", options}
    assert options[:verify] == :verify_peer
    assert options[:server_name_indication] == ~c"smtp-relay.gmail.com"
    assert_received :secure_ehlo
    assert_received {:sender, :verified, "fairbooru@snowpity.org"}
    assert_received {:recipient, :verified, "volunteer@example.test"}
    assert_received {:data, :verified, rendered}
    assert rendered =~ "volunteer@example.test"
    assert_received {:closed, :verified}
  end

  test "a relay without STARTTLS never receives the envelope" do
    Process.put(:extensions, ["AUTH PLAIN"])
    assert {:error, :relay_unavailable} = WorkspaceRelay.submit(message(), SMTP)
    assert_received {:closed, :plain}
    refute_received {:upgrade, _, _}
    refute_received {:sender, _, _}
    refute_received {:recipient, _, _}
    refute_received {:data, _, _}
  end

  test "failure to verify the peer stops delivery without exposing the error" do
    Process.put(:handshake, {:error, "sensitive certificate error"})
    assert {:error, :relay_unavailable} = WorkspaceRelay.submit(message(), SMTP)
    assert_received {:upgrade, _, _}
    assert_received {:closed, :plain}
    refute_received {:sender, _, _}
    refute_received {:recipient, _, _}
    refute_received {:data, _, _}
  end

  test "a refused message is a redacted failure" do
    Process.put(:receipt, {:error, "sensitive recipient error"})
    assert {:error, :relay_unavailable} = WorkspaceRelay.submit(message(), SMTP)
    assert_received {:data, :verified, _}
  end

  test "the deployment probe resets the envelope without sending mail" do
    assert {:ok, %{}} = WorkspaceRelay.submit(:probe, SMTP)
    assert_received {:sender, :verified, "fairbooru@snowpity.org"}
    assert_received :reset
    refute_received {:recipient, _, _}
    refute_received {:data, _, _}
  end

  test "another sender, extra recipient or header injection fails before connection" do
    for invalid <- [
          %{message() | from: {"", "other@example.test"}},
          %{message() | to: [{"", "volunteer@example.test\r\nDATA"}]},
          %{message() | subject: "Subject\nCc: other@example.test"},
          Email.bcc(message(), "other@example.test")
        ] do
      assert {:error, :relay_unavailable} = WorkspaceRelay.submit(invalid, SMTP)
    end

    refute_received :connected
  end
end
