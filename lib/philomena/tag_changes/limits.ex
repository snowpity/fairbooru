defmodule Philomena.TagChanges.Limits do
  @moduledoc """
  Per-identity archive tag change limits. A local role or verification flag
  cannot exempt a website editor.
  """

  alias Philomena.Users.User

  @tag_changes_per_ten_minutes 50
  @rating_changes_per_ten_minutes 1
  @ten_minutes_in_seconds 10 * 60

  @doc """
  Reserve `tag_amount` tag changes and `rating_amount` rating changes for a
  transaction.

  The user may be limited due to making more than 50 tag changes or one rating
  change in the past 10 minutes. A reservation over either limit is undone
  before returning `{:error, :rate_limited}`.

  """
  @spec record_action(User.t() | nil, Postgrex.INET.t(), non_neg_integer(), non_neg_integer()) ::
          :ok | {:error, :rate_limited}
  def record_action(user, ip, tag_amount, rating_amount) do
    case increment_counter(
           tag_count_key(user, ip),
           tag_amount,
           @tag_changes_per_ten_minutes
         ) do
      {:error, :rate_limited} = error ->
        error

      {:ok, nil} ->
        case increment_counter(
               rating_count_key(user, ip),
               rating_amount,
               @rating_changes_per_ten_minutes
             ) do
          {:ok, nil} ->
            :ok

          {:error, :rate_limited} = error ->
            decrement_counter(tag_count_key(user, ip), tag_amount)
            error
        end
    end
  end

  @doc """
  Roll back the tag and rating reservations owned by a transaction.
  """
  @spec rollback_action(User.t() | nil, Postgrex.INET.t(), non_neg_integer(), non_neg_integer()) ::
          :ok
  def rollback_action(user, ip, tag_amount, rating_amount) do
    decrement_counter(tag_count_key(user, ip), tag_amount)
    decrement_counter(rating_count_key(user, ip), rating_amount)

    :ok
  end

  defp increment_counter(_key, 0, _limit), do: {:ok, nil}

  defp increment_counter(key, amount, limit) do
    count = Redix.command!(:redix, ["INCRBY", key, amount])

    if count <= limit do
      Redix.command!(:redix, ["EXPIRE", key, @ten_minutes_in_seconds])
      {:ok, nil}
    else
      decrement_counter(key, amount)
      {:error, :rate_limited}
    end
  end

  defp decrement_counter(_key, 0), do: :ok

  defp decrement_counter(key, amount) do
    Redix.command!(:redix, ["DECRBY", key, amount])
    :ok
  end

  defp tag_count_key(user, ip) do
    "rltcn:#{scope(user, ip)}"
  end

  defp rating_count_key(user, ip) do
    "rltcr:#{scope(user, ip)}"
  end

  defp scope(nil, ip), do: "i:#{ip}"
  defp scope(user, _ip), do: "u:#{user.id}"
end
