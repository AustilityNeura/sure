class ZakatReview::HawlEvidence
  class Invalid < ArgumentError; end

  ENTRY_REFERENCE = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
  INCOME_TREATMENTS = %w[independent separated_profit returned_principal excluded].freeze

  attr_reader :scope_complete, :fifo_confirmed, :calendar_confirmed, :historical_prices, :historical_assets,
    :historical_fx, :local_pricing

  def initialize(answers, date, local_pricing: false, currency: nil)
    @date = date
    @scope_complete = answers["cash_pool_complete"] == "1"
    @fifo_confirmed = answers["fifo_confirmed"] == "1"
    @calendar_confirmed = answers["calendar_confirmed"] == "1"
    @local_pricing = local_pricing
    @historical_fx = {}
    @historical_prices = dated_amounts(answers["historical_prices"], positive: true)
    @historical_assets = dated_amounts(answers["historical_assets"], positive: false)
    if @historical_prices.any? || @historical_assets.any? || answers["historical_ceiling"].present?
      source = answers["historical_source"].to_s.strip
      raise Invalid if source.empty? || source.length > 200
    end
    if local_pricing && (@historical_prices.any? || answers["historical_ceiling"].present?)
      raise Invalid unless answers["historical_market"] == answers["market"] &&
        answers["historical_local_confirmed"] == "1"

      convert_historical_prices(answers, currency) if @historical_prices.any?
    end
    if answers["historical_ceiling"].present?
      @ceiling = amount(answers["historical_ceiling"])
      @ceiling_start = parse_date(answers["historical_start"])
      @ceiling_end = parse_date(answers["historical_end"])
      raise Invalid if @ceiling_end < @ceiling_start
    end
    @accounts = answers.fetch("accounts", {})
  end

  def ceiling_on(day)
    @ceiling if @ceiling && day.between?(@ceiling_start, @ceiling_end)
  end

  def opening(account_id, date, balance)
    lots = records(@accounts.dig(account_id, "opening_lots")).map do |day, value|
      [ parse_date(day, latest: date), amount(value) ]
    end
    raise Invalid if lots.sum(&:last) > [ balance, 0 ].max
    lots
  end

  def acquisition_dates(account_id, entries)
    records(@accounts.dig(account_id, "acquisition_dates")).to_h do |reference, day|
      entry = entries[entry_reference(reference)]
      raise Invalid unless entry && entry.amount.negative? && %i[cash refund trade_proceeds income_review].include?(entry.kind)
      [ entry.id, parse_date(day, latest: entry.date) ]
    end
  end

  def income_treatments(account_id, entries)
    records(@accounts.dig(account_id, "income_treatments")).to_h do |reference, treatment|
      entry = entries[entry_reference(reference)]
      raise Invalid unless entry && entry.amount.negative? && %i[cash income_review refund trade_proceeds].include?(entry.kind) &&
        INCOME_TREATMENTS.include?(treatment)

      [ entry.id, treatment ]
    end
  end

  def spending_sources(account_id, entries)
    records(@accounts.dig(account_id, "spending_sources"), columns: 3).each_with_object({}) do |(reference, source, value), result|
      entry = entries[entry_reference(reference)]
      raise Invalid unless entry && entry.amount.positive?
      source = entry_reference(source) unless source.match?(/\Aopening-[0-9a-f-]+-[1-9]\d*\z/)
      (result[entry.id] ||= []) << [ source, amount(value) ]
    end
  end

  private
    def convert_historical_prices(answers, currency)
      original = answers["historical_currency"]
      raise Invalid unless original.to_s.match?(/\A[A-Z]{3}\z/) && Money::Currency.as_options.any? { |option| option.iso_code == original }
      return if original == currency

      saved = answers["historical_fx"]
      rates = if saved
        saved.transform_keys { |date| Date.iso8601(date) }.transform_values { |rate| BigDecimal(rate) }
      else
        ExchangeRate.where(from_currency: original, to_currency: currency, date: @historical_prices.keys).pluck(:date, :rate).to_h
      end
      @historical_prices = @historical_prices.each_with_object({}) do |(day, amount), prices|
        rate = rates[day]
        next unless ExchangeRate.valid_rate?(rate)

        @historical_fx[day.iso8601] = rate.to_s("F")
        prices[day] = amount * rate
      end
    end

    def dated_amounts(raw, positive:)
      values = records(raw).map do |day, value|
        [ parse_date(day, latest: @date - 1), amount(value, positive: positive) ]
      end
      raise Invalid if values.map(&:first).uniq.size != values.size
      values.to_h
    end

    def records(raw, columns: 2)
      text = raw.to_s
      raise Invalid if text.bytesize > 64_000
      text.lines.filter_map do |line|
        next if line.strip.empty?
        cells = line.strip.split(",", -1).map(&:strip)
        raise Invalid unless cells.length == columns && cells.none?(&:empty?)
        cells
      end
    end

    def parse_date(raw, latest: @date)
      raise Invalid unless raw.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      day = Date.iso8601(raw)
      raise Invalid if day > latest || day.year < 1900
      day
    rescue Date::Error
      raise Invalid
    end

    def amount(raw, positive: true)
      raise Invalid unless raw.to_s.match?(/\A\d{1,16}(?:\.\d{1,8})?\z/)
      value = BigDecimal(raw)
      raise Invalid if positive && value.zero?
      value
    end

    def entry_reference(raw)
      raise Invalid unless raw.match?(ENTRY_REFERENCE)
      raw.downcase
    end
end
