defmodule Vutuv.Moderation.AccountHiddenQueryTest do
  # The three synchronized definitions of "the author is hidden" — the struct
  # predicate `Vutuv.Moderation.account_hidden?/1`, the correlated EXISTS
  # macro `account_hidden/1`, and the row-bound twin `account_hidden_row/1` —
  # must agree on every state, and both query forms must actually execute
  # against Postgres. The pending-approval arm is the trap: its column name
  # ends in `?`, and Ecto's fragment/2 counts EVERY `?` in its string as a
  # placeholder — the row form references the column through the AST (Ecto
  # quotes it), the EXISTS form spells it `\?`-escaped. A regression here is
  # a compile error or wrong SQL, never a silent miss, which is exactly why
  # both forms get a live round trip in every state below.
  use Vutuv.DataCase, async: true

  import Vutuv.Moderation.Query

  alias Vutuv.Accounts.User
  alias Vutuv.Moderation
  alias Vutuv.Posts.Post

  defp states do
    now = NaiveDateTime.utc_now(:second)
    future = NaiveDateTime.add(now, 86_400)

    [
      {[], false},
      {[approval_pending?: true], true},
      {[frozen_at: now], true},
      {[deactivated_at: now], true},
      {[unreachable_at: now], true},
      {[suspended_until: future], true}
    ]
  end

  test "the EXISTS macro executes and agrees with the struct predicate" do
    for {attrs, hidden?} <- states() do
      author = insert(:activated_user, attrs)
      post = insert(:post, user: author)

      assert Moderation.account_hidden?(author) == hidden?

      shown =
        Repo.exists?(from(p in Post, where: p.id == ^post.id and not account_hidden(p.user_id)))

      assert shown == !hidden?, "EXISTS form disagreed for #{inspect(attrs)}"
    end
  end

  test "the row macro executes and agrees with the struct predicate" do
    for {attrs, hidden?} <- states() do
      author = insert(:activated_user, attrs)
      post = insert(:post, user: author)

      shown =
        Repo.exists?(
          from(p in Post,
            join: u in User,
            as: :author,
            on: u.id == p.user_id,
            where: p.id == ^post.id and not account_hidden_row(u)
          )
        )

      assert shown == !hidden?, "row form disagreed for #{inspect(attrs)}"
    end
  end
end
