require "test_helper"

class ZakatReview::LocalMetalPricingTest < ActiveSupport::TestCase
  setup do
    travel_to Time.utc(2024, 6, 1, 12)
    @date = Date.current
    @service = ZakatReview::MetalQuote
    @bulletin = Rails.root.join("test/fixtures/files/zakat_jordan_gold.html").read
  end

  test "uses the dated Jordan dealer bid separately from the Palestine market in USD" do
    stub_request(:get, @service::Jordan::PAGE).to_return(body: @bulletin)
    ExchangeRate.create!(from_currency: "JOD", to_currency: "USD", date: @date, rate: "1.4")
    ExchangeRate.create!(from_currency: "ILS", to_currency: "USD", date: @date, rate: "0.27")
    jordan = @service.current(market: "JO", currency: "USD", date: @date).quote
    palestine = manual("PS", "ILS", "450", currency: "USD").fetch("metal_quote")

    assert_equal BigDecimal("8075"), @service.gold_nisab(@service.current(market: "JO", currency: "JOD", date: @date).quote)
    assert_equal BigDecimal("38250"), @service.gold_nisab(manual("PS", "ILS", "450").fetch("metal_quote"))
    assert_equal BigDecimal("11305"), @service.gold_nisab(jordan)
    assert_equal BigDecimal("10327.5"), @service.gold_nisab(palestine)
    assert_equal [ "PS", "ILS", "USD", @date.iso8601 ], palestine.dig("records", "gold").values_at("market", "currency", "report_currency", "fx_date")
    assert_equal :manual, @service.current(market: "PS", currency: "USD", date: @date).status
  end

  test "binds signed quotes to the market, date, currency, basis and freshness" do
    stub_request(:get, @service::Jordan::PAGE).to_return(body: @bulletin)
    quote = @service.current(market: "JO", currency: "JOD", date: @date).quote
    token = @service.sign(quote)
    assert_equal quote, @service.verify(token, market: "JO", currency: "JOD", date: @date)
    assert_nil @service.verify(token, market: "PS", currency: "JOD", date: @date)
    assert_nil @service.verify(token, market: "JO", currency: "USD", date: @date)
    assert_nil @service.verify(token, market: "JO", currency: "JOD", date: @date - 1)
    assert_nil @service.verify("0#{token}", market: "JO", currency: "JOD", date: @date)
    travel 31.minutes
    assert_nil @service.verify(token, market: "JO", currency: "JOD", date: @date)
  end

  test "rejects missing timestamps and reversed bids and only displays previous quotes with their date" do
    stub_request(:get, @service::Jordan::PAGE).to_return(
      { body: @bulletin.sub("٩:٠٠", "٨:٠٠").sub("٠١‏/٠٦", "٣١‏/٠٥") },
      { body: @bulletin.sub("95.000", "102.000") },
      { body: @bulletin.sub("آخر تحديث:", "السعر الحالي") },
      { body: @bulletin.sub("٠٩:٠٠ ص", "٠٩:٠٠ م") }
    )
    result = @service.current(market: "JO", currency: "JOD", date: @date)
    assert_equal :stale, result.status
    assert_equal "2024-05-31", result.previous.first["date"]
    assert_nil result.quote
    assert_equal :unavailable, @service.current(market: "JO", currency: "JOD", date: @date).status
    assert_equal :unavailable, @service.current(market: "JO", currency: "JOD", date: @date).status
    assert_nil @service.current(market: "JO", currency: "JOD", date: @date).quote
  end

  test "validates dated manual evidence and marks purity normalization" do
    values = { "gold_purity" => "21", "quote_unit" => "ozt", "quote_normalized" => "1" }
    record = manual("PS", "ILS", "3110.34768", **values).dig("metal_quote", "records", "gold")
    assert_equal "100.0", record["original_per_gram"]
    assert record["normalized"]
    assert_in_delta 114.2857142857, record["report_per_gram"].to_d, 0.0000000001
    assert_nil manual("PS", "ILS", "450", "quote_date" => (@date - 1).iso8601)["gold_price"]
    assert_nil manual("PS", "ILS", "450", "quote_market" => "JO")["gold_price"]
    assert_nil manual("PS", "ILS", "450", "gold_purity" => "21")["gold_price"]
  end

  test "converts local historical evidence using exact dated FX and ignores indicative XAU for Hawl" do
    opening = @date - 370
    prior = @date - 1
    ExchangeRate.create!(from_currency: "ILS", to_currency: "USD", date: prior, rate: "0.27")
    answers = { "market" => "PS", "historical_market" => "PS", "historical_currency" => "ILS",
      "historical_source" => "Dated dealer records", "historical_local_confirmed" => "1",
      "historical_prices" => "#{prior - 1},450\n#{prior},450",
      "accounts" => { "cash" => { "opening_lots" => "#{opening},20000" } } }
    evidence = ZakatReview::HawlEvidence.new(answers, @date, local_pricing: true, currency: "USD")
    assert_equal({ prior => BigDecimal("121.5") }, evidence.historical_prices)
    assert_equal({ prior.iso8601 => "0.27" }, evidence.historical_fx)
    assert_raises(ZakatReview::HawlEvidence::Invalid) do
      ZakatReview::HawlEvidence.new(answers.merge("historical_market" => "JO"), @date, local_pricing: true, currency: "USD")
    end

    account = ZakatReview::Hawl::Account.new(currency: "USD", share: 1, opening_on: opening,
      opening_amount: 20_000, balances: { opening => 20_000, @date => 20_000 })
    rates = (opening...@date).to_h { |day| [ [ "XAU", "USD", day ], BigDecimal("3110.34768") ] }
    hawl = ->(facts) do
      verified = ZakatReview::HawlEvidence.new(facts, @date, local_pricing: true, currency: "USD")
      ZakatReview::Hawl.new(date: @date, currency: "USD", accounts: { "cash" => account }, events: [], pairs: [],
        rates: rates, evidence: verified, gold_price: BigDecimal("121.5"), other_value: 0)
    end
    assert_equal 20_000, hawl.call(answers).rows.fetch("cash")[:unknown]
    bounded = answers.merge("historical_ceiling" => "125", "historical_start" => opening.iso8601, "historical_end" => @date.iso8601)
    assert_equal 20_000, hawl.call(bounded).rows.fetch("cash")[:mature]
  end

  private
    def manual(market, original, amount, currency: original, **overrides)
      answers = { "gold_price" => amount, "gold_purity" => "24", "quote_source" => "Local dealer",
        "quote_date" => @date.iso8601, "quote_market" => market, "quote_confirmed" => "1",
        "quote_currency" => original, "quote_unit" => "g" }.merge(overrides)
      @service.apply(answers, quote: nil, market: market, currency: currency, date: @date)
    end
end
