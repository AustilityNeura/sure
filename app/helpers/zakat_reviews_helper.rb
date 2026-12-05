module ZakatReviewsHelper
  DEMO_ACCOUNT_LABELS = {
    "Demo Checking" => :checking,
    "Demo Apartment" => :apartment,
    "Demo Savings" => :savings,
    "Demo Rent" => :rent
  }.freeze

  def zakat_account_label(name)
    label = DEMO_ACCOUNT_LABELS[name]
    I18n.locale == :ar && label ? t("zakat.demo_accounts.#{label}") : name
  end

  ZAKAT_HISTORY_FIELDS = %w[opening_lots acquisition_dates spending_sources income_treatments].freeze

  def zakat_history_available?(account, input, hawl)
    input["kind"].in?(%w[cash rent]) && (hawl&.rows&.key?(account.id) || input.values_at(*ZAKAT_HISTORY_FIELDS).any?(&:present?))
  end

  def zakat_history_movements(entries)
    entries.to_h do |entry|
      [ entry.id, { label: [ entry.name, l(entry.date, format: :short), zakat_money(entry.amount.abs, entry.currency) ].join(" · "), date: entry.date.iso8601 } ]
    end
  end

  def zakat_history_options(movements)
    movements.map { |id, entry| { value: id, label: entry.fetch(:label) } }
  end

  def zakat_opening_options(account, input)
    input["opening_lots"].to_s.lines.reject(&:blank?).each_with_index.map do |line, index|
      date, amount = line.strip.split(",", 2).map(&:strip)
      { value: "opening-#{account.id}-#{index + 1}", label: t("zakat.journey.history.opening_option", date: date, amount: amount, currency: account.currency) }
    end
  end

  def zakat_issue_step(key, name, accounts, selections)
    if name.present?
      account = accounts.find { |candidate| candidate.name == name && selections.key?(candidate.id) }
      return "account-#{account.id}" if account
    end

    case key
    when :quote, :gold_quote, :silver_quote, :date then "date"
    when :empty then "assets"
    when :attestation, :hawl_fifo then "review"
    else "evidence"
    end
  end

  def zakat_select_items(options)
    options.map { |label, code| { label: label, value: code } }
  end

  def zakat_market_currencies
    country_options.to_h { |_, code| [ code, ZakatReview::MetalQuote.default_currency(code) ] }.compact
  end

  def zakat_money(amount, currency)
    format_money(Money.new(BigDecimal(amount.to_s), currency),
      unit: currency, format: "%n %u", significant: false, strip_insignificant_zeros: true)
  end

  def zakat_market_name(code)
    country_options.find { |_, value| value == code }&.first || code
  end

  def zakat_quote_currencies
    Money::Currency.as_options.map(&:iso_code)
  end

  def zakat_comparison_rows(report)
    saved = report.review.snapshot
    current = report.cash_summary
    %w[cash mature_cash].map do |key|
      { key: key, before: saved.dig("cash_summary", key), after: current[key] }
    end + [ { key: "estimate", before: saved["total"], after: (report.calculation.total if report.complete?) } ]
  end

  def zakat_breakdown_rows(report)
    included = report.rows.pluck(:kind)
    report.calculation.due.select do |section, _|
      included.include?(section) || report.calculation.amounts.fetch(section).first.positive?
    end
  end

  def zakat_kinds(account)
    treatments = ZakatReview::ASSET_TREATMENTS.fetch(account.accountable_type, []).map do |kind|
      [ zakat_treatment(kind, investment: account.investment?), kind ]
    end
    [ [ t("zakat.skip"), "" ], *treatments, [ t("zakat.unsure"), "unknown" ] ]
  end

  def zakat_treatment(kind, investment: false)
    return t("zakat.brokerage_cash") if investment && kind == "cash"
    return t("zakat.sections.#{kind}") if ZakatReview::Calculation::SECTIONS.include?(kind)

    t("zakat.coverage.purposes.#{kind}")
  end

  def zakat_options(keys, namespace)
    keys.map { |key| [ t("zakat.coverage.#{namespace}.#{key}"), key ] }
  end
end
