class ZakatReview::MetalQuote
  SOURCE_NAME = "Standard Bullion"
  SOURCE_URL = "https://standardbullion.com"
  FEED_URL = "#{SOURCE_URL}/spot-prices.json"
  GRAMS_PER_OUNCE = BigDecimal("31.1034768")
  MAX_QUOTE_AGE = 24.hours
  FX_LOOKBACK = ExchangeRate::Provided::NEAREST_RATE_LOOKBACK_DAYS
  SYMBOLS = { "gold" => "XAU", "silver" => "XAG" }.freeze
  INTERNATIONAL = "international"
  PROVIDERS = { "JO" => :Jordan }.freeze
  PURE = { "gold" => 24, "silver" => 100 }.freeze
  UNITS = { "g" => 1, "ozt" => GRAMS_PER_OUNCE }.freeze
  LocalResult = Struct.new(:status, :quote, :previous, keyword_init: true)

  extend SslConfigurable

  class << self
    def current(market:, currency:, date:)
      provider = PROVIDERS[market]
      return LocalResult.new(status: :manual) unless provider
      return LocalResult.new(status: :historical) unless date == Date.current

      rows = Rails.cache.fetch([ "zakat", "local_gold", market, date.iso8601, "dealer_buy", 1 ], expires_in: 3.minutes) do
        const_get(provider).fetch
      end
      rows = rows.select { |row| row["market"] == market && row["basis"] == "dealer_buy" && PURE.key?(row["metal"]) }
      dated = rows.select { |row| fresh_local?(row, date) }
      if dated.empty?
        previous = rows.select { |row| row["date"] < date.iso8601 && Time.iso8601(row["quoted_at"]) <= Time.current }
        return LocalResult.new(status: rows.empty? ? :unavailable : :stale, previous: previous)
      end

      rates = {}
      converted = dated.filter_map { |row| convert(row, currency, date, rates) }
      return LocalResult.new(status: :exchange) if converted.empty?

      LocalResult.new(status: :local, quote: bundle(converted, market, currency, date))
    end

    def benchmark(currency:)
      date = Date.current
      feed = Rails.cache.fetch([ "zakat", "indicative_metal_bids", date.iso8601 ], expires_in: 3.minutes) { fetch_feed }
      return unless feed && fresh?(Time.iso8601(feed.fetch("quoted_at")))

      rate, fx_date, fx_source = currency_rate("USD", currency, date)
      return unless rate

      prices = feed.fetch("bids").transform_values do |bid|
        (BigDecimal(bid) * rate / GRAMS_PER_OUNCE).to_s("F")
      end
      return unless prices.values.all? { |price| ExchangeRate.valid_rate?(price) }

      { "date" => date.iso8601, "currency" => currency, "quoted_at" => feed.fetch("quoted_at"),
        "prices" => prices, "fx_rate" => rate.to_s("F"), "fx_date" => fx_date&.iso8601, "fx_source" => fx_source,
        "type" => "indicative", "basis" => "wholesale_bid" }
    end

    def international(currency:, date:)
      return if date.future?

      quotes = live_international_records(currency, date) if date == Date.current
      quotes = stored_international_records(currency, date) if quotes.blank?
      missing = SYMBOLS.except(*quotes.pluck("metal"))
      quotes += dated_international_records(missing, currency, date) if missing.any?
      bundle(quotes, INTERNATIONAL, currency, date) if quotes.present?
    end

    def sign(quote)
      verifier.generate(quote, purpose: :local_metal_quote, expires_in: 30.minutes)
    end

    def verify(token, market:, currency:, date:)
      return unless token.is_a?(String) && token.present? && !date.future?

      quote = verifier.verified(token, purpose: :local_metal_quote)
      return unless quote && quote.values_at("market", "date", "currency") == [ market, date.iso8601, currency ]

      records = quote.fetch("records").values
      quote if records.any? && records.all? { |row| valid_quote_record?(row, market, currency, date, automatic: true) }
    rescue ArgumentError, KeyError
      nil
    end

    def apply(answers, quote:, market:, currency:, date:)
      result = answers.except("gold_price", "silver_price").merge("market" => market)
      return result unless market == INTERNATIONAL || valid_market?(market)

      records = (quote&.fetch("records") || {}).dup
      rates = {}
      PURE.each_key do |metal|
        next if answers["#{metal}_price"].blank?

        records.delete(metal)
        row = manual_record(answers, market, metal, date)
        converted = convert(row, currency, date, rates) if row
        if converted
          records[metal] = converted
        else
          result["quote_issue"] = row ? "quote_exchange" : "local_quote_inputs"
        end
      end
      return result if records.empty?

      local = bundle(records.values, market, currency, date)
      result.merge(local.fetch("prices").transform_keys { |metal| "#{metal}_price" }, "metal_quote" => local)
    end

    def assessed_price(record, metal:, value:, market:, currency:, date:)
      return unless record && record["metal"] == metal && record["report_per_gram"] == value &&
        valid_quote_record?(record, market, currency, date, automatic: false) && ExchangeRate.valid_rate?(value)

      BigDecimal(value)
    end

    def valid_market?(market)
      market.is_a?(String) && market.match?(/\A[A-Z]{2}\z/) && ISO3166::Country.new(market).present?
    end

    def default_currency(market)
      return "ILS" if market == "PS"

      ISO3166::Country.new(market)&.currency_code if valid_market?(market)
    end

    def gold_nisab(quote)
      price = quote.dig("prices", "gold")
      BigDecimal(price) * ZakatReview::Calculation::GOLD_NISAB if price
    end

    private
      def live_international_records(currency, date)
        current = benchmark(currency: "USD")
        return [] unless current

        rates = {}
        current.fetch("prices").filter_map do |metal, amount|
          row = international_record(metal, date, "USD", amount, "wholesale_bid", SOURCE_NAME)
          convert(row.merge("quoted_at" => current.fetch("quoted_at"), "source_url" => SOURCE_URL), currency, date, rates)
        end
      end

      def stored_international_records(currency, date)
        rates = ExchangeRate.where(from_currency: SYMBOLS.values, to_currency: [ currency, "USD" ], date: date)
          .pluck(:from_currency, :to_currency, :rate).to_h { |symbol, code, rate| [ [ symbol, code ], rate ] }
        conversions = {}
        SYMBOLS.filter_map do |metal, symbol|
          original = ExchangeRate.valid_rate?(rates[[ symbol, currency ]]) ? currency : "USD"
          rate = rates[[ symbol, original ]]
          next unless ExchangeRate.valid_rate?(rate)

          row = international_record(metal, date, original, rate.to_s("F"), "stored_spot", "Sure (#{symbol})")
          convert(row.merge("unit" => "ozt"), currency, date, conversions)
        end
      end

      def dated_international_records(symbols, currency, date)
        provider = Provider::Frankfurter.new(timeout: 3, max_retries: 0)
        symbols.filter_map do |metal, symbol|
          response = provider.fetch_exchange_rate(from: symbol, to: currency, date: date)
          row = response.data if response.success?
          next unless row&.date == date && ExchangeRate.valid_rate?(row.rate)

          record = international_record(metal, date, currency, row.rate.to_s, "stored_spot", "Frankfurter (#{symbol})")
          convert(record.merge("unit" => "ozt", "source_url" => "https://frankfurter.dev/"), currency, date, {})
        end
      end

      def international_record(metal, date, currency, amount, basis, source)
        { "market" => INTERNATIONAL, "metal" => metal, "purity" => PURE.fetch(metal).to_s, "unit" => "g",
          "currency" => currency, "basis" => basis, "type" => "international", "date" => date.iso8601,
          "source" => source, "amount" => amount }
      end

      def valid_quote_record?(row, market, currency, date, automatic:)
        return false unless row.values_at("market", "date", "report_currency") == [ market, date.iso8601, currency ] && PURE.key?(row["metal"])

        case row.values_at("type", "basis")
        when [ "manual", "dealer_buy" ]
          !automatic
        when [ "local", "dealer_buy" ]
          market != INTERNATIONAL && (!automatic || (date == Date.current && fresh_local?(row, date)))
        when [ "international", "stored_spot" ]
          market == INTERNATIONAL
        when [ "international", "wholesale_bid" ]
          market == INTERNATIONAL && (!automatic || (date == Date.current && fresh_local?(row, date)))
        else
          false
        end
      end

      def verifier
        Rails.application.message_verifier("zakat-metal-quote")
      end

      def bundle(rows, market, currency, date)
        records = rows.index_by { |row| row.fetch("metal") }
        { "market" => market, "date" => date.iso8601, "currency" => currency,
          "records" => records, "prices" => records.transform_values { |row| row.fetch("report_per_gram") },
          "metals" => records.keys }
      end

      def manual_record(answers, market, metal, date)
        return unless answers["quote_date"] == date.iso8601 && answers["quote_confirmed"] == "1" &&
          answers["quote_market"] == market

        source = answers["quote_source"].to_s.strip
        unit = answers["quote_unit"]
        currency = answers["quote_currency"]
        purity = decimal(answers["#{metal}_purity"])
        amount = decimal(answers["#{metal}_price"])
        return unless source.present? && source.length <= 200 && UNITS.key?(unit) && valid_currency?(currency) &&
          purity && purity <= PURE.fetch(metal) && amount
        return if purity != PURE.fetch(metal) && answers["quote_normalized"] != "1"

        { "market" => market, "metal" => metal, "purity" => purity.to_s("F"), "unit" => unit, "currency" => currency,
          "basis" => "dealer_buy", "type" => "manual", "quality" => "user_confirmed", "historical" => true,
          "date" => date.iso8601, "source" => source, "source_url" => source_url(source), "amount" => amount.to_s("F") }
      end

      def convert(row, currency, date, rates)
        original = row.fetch("currency")
        rate, fx_date, fx_source = rates.fetch(original) do
          rates[original] = currency_rate(original, currency, date) ||
            (jordan_reference_rate(original, currency, date) if row["type"] == "international")
        end
        return unless rate && ExchangeRate.valid_rate?(rate)

        purity = decimal(row.fetch("purity"))
        price = decimal(row.fetch("amount"))
        pure = PURE.fetch(row.fetch("metal"))
        return unless price && purity && purity <= pure

        gram = price / UNITS.fetch(row.fetch("unit"))
        pure_gram = gram * pure / purity
        row.merge("report_currency" => currency, "original_per_gram" => gram.to_s("F"),
          "pure_per_gram" => pure_gram.to_s("F"), "report_per_gram" => (pure_gram * rate).to_s("F"),
          "normalized" => purity != pure, "fx_rate" => rate.to_s("F"), "fx_date" => fx_date&.iso8601, "fx_source" => fx_source)
      end

      def decimal(value)
        return unless value.to_s.match?(/\A\d{1,16}(?:\.\d{1,8})?\z/)

        amount = BigDecimal(value.to_s)
        amount if amount.positive?
      end

      def valid_currency?(code)
        code.is_a?(String) && code.match?(/\A[A-Z]{3}\z/) && Money::Currency.as_options.any? { |option| option.iso_code == code }
      end

      def source_url(source)
        url = URI.parse(source)
        source if url.is_a?(URI::HTTP) && url.host.present? && url.userinfo.nil?
      rescue URI::InvalidURIError
        nil
      end

      def fresh_local?(row, date)
        row["date"] == date.iso8601 && fresh?(Time.iso8601(row.fetch("quoted_at")))
      rescue ArgumentError, KeyError
        false
      end

      def fetch_feed
        client = Faraday.new(ssl: faraday_ssl_options) do |request|
          request.options.open_timeout = 2
          request.options.timeout = 3
          request.response :raise_error
        end
        response = client.get(FEED_URL)
        data = JSON.parse(response.body, decimal_class: BigDecimal)
        return unless data.is_a?(Hash) && data["unit"] == "USD per troy ounce" && data["metals"].is_a?(Array)

        quoted_at = Time.iso8601(data["updated"].to_s)
        return unless fresh?(quoted_at)

        bids = SYMBOLS.transform_values do |symbol|
          entries = data["metals"].select { |entry| entry.is_a?(Hash) && entry["symbol"] == symbol }
          bid = entries.first&.fetch("bid", nil)
          return unless entries.one? && ExchangeRate.valid_rate?(bid)

          BigDecimal(bid.to_s).to_s("F")
        end
        { "quoted_at" => quoted_at.utc.iso8601, "bids" => bids }
      rescue Faraday::Error, JSON::ParserError, ArgumentError
        nil
      end

      def fresh?(time)
        time.between?(MAX_QUOTE_AGE.ago, Time.current)
      end

      def currency_rate(from, currency, date)
        return [ BigDecimal("1") ] if from == currency

        dates = (date - FX_LOOKBACK)..date
        stored = ExchangeRate.find_stored_rate(from: from, to: currency, date: date)
        if stored && dates.cover?(stored.date) && ExchangeRate.valid_rate?(stored.rate)
          return [ BigDecimal(stored.rate.to_s), stored.date, "Sure" ]
        end

        response = Provider::Frankfurter.new(timeout: 3, max_retries: 0)
          .fetch_exchange_rate(from: from, to: currency, date: date)
        fx = response.data if response.success?
        return unless fx && fx.date && dates.cover?(fx.date) && ExchangeRate.valid_rate?(fx.rate)

        [ BigDecimal(fx.rate.to_s), fx.date, "Frankfurter" ]
      end

      def jordan_reference_rate(from, currency, date)
        return unless from == "USD" && currency == "JOD" && date >= Date.new(1995, 10, 1)

        # Central Bank of Jordan published middle rate for the USD peg.
        [ BigDecimal("0.709"), date, "Central Bank of Jordan" ]
      end
  end
end
