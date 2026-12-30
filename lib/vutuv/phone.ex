defmodule Vutuv.Phone do
  @moduledoc """
  Phone-number presentation helpers built on `ExPhoneNumber`, a port of
  Google's libphonenumber.

  Stored numbers are free-form strings (`Vutuv.Profiles.PhoneNumber` only
  loosely validates the shape), so every function here tolerates anything: an
  unparseable value falls back to the original text for display and to a
  digit-stripped target for the `tel:` link.
  """

  alias ExPhoneNumber.Metadata
  alias Vutuv.Cldr.Territory

  # Numbers are stored by a mostly-German userbase; this is the region used to
  # interpret a value typed without an international `+` prefix.
  @default_region "DE"

  @doc """
  The number as it should be *shown* to a viewer using `locale`.

  Phone numbers are always displayed in one canonical international shape: the
  `+country` prefix, then the national area code in parentheses, then the
  remaining subscriber digits (`"+49 261 9886803"` -> `"+49 (261) 9886803"`).
  The `locale` argument is accepted for call-site compatibility, but the
  presentation no longer changes with the viewer's language. An unparseable or
  invalid value returns the stored text unchanged.
  """
  def national(value, locale)

  def national(value, _locale) when is_binary(value), do: display(value)
  def national(value, _locale), do: value

  @doc """
  The number in the canonical display form (`"+49 (261) 9886803"`): the
  international `+country` prefix, the area code in parentheses, and the rest
  grouped as libphonenumber formats it. Whenever the value parses as a valid
  number this is used everywhere a number is shown (profile, CVs, agent docs,
  email bodies); an unparseable or invalid value returns the stored text
  unchanged.
  """
  def display(value) when is_binary(value) do
    case parse(value) do
      {:ok, number} -> format_valid(number, value)
      _ -> value
    end
  end

  # Formats `number` in the canonical parenthesised international shape only
  # when libphonenumber recognises it as a *valid* number, otherwise falls back
  # to the original `value` text. Same guard `normalize/1` uses: junk that
  # merely parses (wrong length or pattern) is never reformatted, it passes
  # through untouched.
  defp format_valid(number, value) do
    if ExPhoneNumber.is_valid_number?(number) do
      international_with_area_code(number)
    else
      value
    end
  end

  defp international_with_area_code(number) do
    country = "+#{number.country_code}"
    national = ExPhoneNumber.format(number, :national)

    if String.starts_with?(national, "(") do
      "#{country} #{national}"
    else
      case national |> String.replace_prefix("0", "") |> String.split(" ", parts: 2) do
        [area, rest] -> "#{country} (#{area}) #{rest}"
        [only] -> "#{country} (#{only})"
      end
    end
  end

  @doc """
  Canonicalises a typed phone number for storage, or rejects it.

  Parses `value` against the default region (`#{@default_region}`) and, **only**
  when it is a number libphonenumber recognises as *valid* (the right length and
  pattern for its region, so junk like `"12"` or `"not a phone"` never passes),
  returns `{:ok, formatted}` in international format: a German local number such
  as `"0261-123456"` becomes `{:ok, "+49 261 123456"}`. A foreign number keeps
  its own country code (`"+421903419345"` -> `{:ok, "+421 903 419 345"}`), so we
  never reinterpret it as German. Anything unparseable or not a valid number
  returns `:error`, so `Vutuv.Profiles.PhoneNumber.changeset/2` can refuse it.
  """
  def normalize(value) when is_binary(value) do
    with {:ok, number} <- parse(value),
         true <- ExPhoneNumber.is_valid_number?(number) do
      {:ok, ExPhoneNumber.format(number, :international)}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  @doc """
  The country annotation for a number *as it is displayed to a `locale` viewer*,
  or `nil` when there is nothing to annotate (issue #892).

  Returns `{flag, region, calling_code}` — e.g. `{"🇩🇪", "DE", 49}` — where the
  flag is the CLDR unicode flag emoji for the number's ISO region (from
  `Vutuv.Cldr.Territory`) and `region`/`calling_code` feed the "+49 is the
  calling code of DE" tooltip.

  Every valid number keeps its international `+` prefix in the canonical
  display form, so every parseable number gets its flag regardless of the
  viewer's locale. Unparseable values and unknown regions return `nil`.
  """
  def country_flag(value, _locale) when is_binary(value) do
    with {:ok, number} <- parse(value),
         true <- ExPhoneNumber.is_valid_number?(number),
         region when is_binary(region) <- Metadata.get_region_code_for_number(number),
         {:ok, flag} <- Territory.to_unicode_flag(region) do
      {flag, region, number.country_code}
    else
      _ -> nil
    end
  end

  @doc """
  The `tel:` target for a number: the canonical E.164 form (`+492619886803`)
  whenever the value parses, otherwise a digit-stripped fallback that keeps a
  leading `+`. `tel:` URIs must carry no spaces or punctuation.
  """
  def tel(value) when is_binary(value) do
    case parse(value) do
      {:ok, number} -> ExPhoneNumber.format(number, :e164)
      _ -> String.replace(value, ~r/(?!^\+)[^\d]/, "")
    end
  end

  # ExPhoneNumber.parse/2 returns {:error, _} for clearly-bad input; wrap it so
  # any unexpected raise on exotic input also degrades to the fallback path.
  defp parse(value) do
    ExPhoneNumber.parse(value, @default_region)
  rescue
    _ -> {:error, :unparseable}
  end
end
