require "test_helper"

class ZakatReviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.to_h.merge("preview_features_enabled" => true))
    sign_in @user
    @account = @user.family.accounts.create!(name: "Hawl checking", owner: @user, currency: "USD", balance: 9000,
      accountable: Depository.new, status: "active")
    @date = Date.new(2024, 6, 1)
    @opening = Date.new(2023, 5, 1)
    @account.entries.create!(date: @opening, name: "Opening cash", amount: 0, currency: "USD",
      entryable: Valuation.new(kind: "opening_anchor"))
    add_transaction(@opening + 1, -9000, "Original wages")
    @balance = @account.balances.create!(date: @date, currency: "USD", balance: 9000, start_cash_balance: 9000)
    @params = { assessment_date: @date.iso8601, review: { gold_price: "100", quote_source: "Dated dealer receipt", confirmed: "1",
      market: "PS", quote_market: "PS", quote_date: @date.iso8601, quote_currency: "USD", quote_unit: "g",
      gold_purity: "24", silver_purity: "100", quote_confirmed: "1", historical_market: "PS", historical_currency: "USD", historical_local_confirmed: "1",
      historical_ceiling: "100", historical_source: "Verified daily price series", historical_start: @opening.iso8601,
      historical_end: @date.iso8601, cash_pool_complete: "1" },
      accounts: { @account.id => { kind: "cash", share: "100" } } }
  end

  test "shows a separate Zakat navigation entry only with preview access" do
    get reports_path
    assert_response :success
    assert_select "nav a[href=?]", zakat_reviews_path, text: I18n.t("zakat.title")
    assert_select "main a[href=?]", zakat_reviews_path, count: 0
    assert_select "[data-app-layout-target='leftSidebar']:not([inert])"

    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    get reports_path
    assert_response :success
    assert_select "a[href=?]", zakat_reviews_path, count: 0

    get zakat_reviews_path
    assert_redirected_to root_path
  end

  test "saves a dated review, then reports a correction without changing the saved total" do
    get new_zakat_review_path
    assert_response :success
    assert_select "#zakat-review-heading"
    assert_select "[data-app-layout-target='leftSidebar'][inert]"
    assert_select "[data-app-layout-persist-sidebar-toggles-value='false']"
    assert_select "[data-app-layout-target='mobileSidebar']"
    assert_select "nav a[aria-current=page][href=?]", zakat_reviews_path
    assert_select "input[name=?][data-zakat-kind]", "accounts[#{@account.id}][kind]"
    assert_select "input[name=?]", "accounts[#{@account.id}][recent]", count: 0
    analyze
    @params[:accounts][@account.id][:recent] = "8000" # A derived amount supplied by a client has no effect.
    analyze
    @params[:accounts][@account.id][:opening_lots] = "" # The history editor is added after analysis.
    assert_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    review = ZakatReview.find_by!(user: @user)
    assert_equal 225, review.snapshot.fetch("total").to_d
    assert_equal 9000, review.snapshot.dig("cash_summary", "cash").to_d
    assert_equal 9000, review.snapshot.dig("cash_summary", "mature_cash").to_d
    get zakat_review_path(review)
    assert_select "h2", text: I18n.t("zakat.coverage.subtotal")
    assert_select "#zakat-comparison-heading", count: 0
    get zakat_review_path(review, locale: "ar")
    assert_select "section[aria-labelledby=zakat-estimate-heading] dd bdi", text: "2.5%"
    assert_select "#zakat-breakdown table tbody tr", count: 1
    add_transaction(@date - 1, 700, "Backdated expense")
    @balance.update!(start_cash_balance: 8300, balance: 8300)
    get zakat_review_path(review)
    assert_response :success
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_select "meta[name=turbo-cache-control][content=no-cache]"
    assert_select "h2", text: I18n.t("zakat.provisional")
    assert_select "h2#zakat-comparison-heading", text: I18n.t("zakat.comparison.title")
    assert_select "section[aria-labelledby=zakat-comparison-heading] table tbody tr", count: 3
    assert_select "section[aria-labelledby=zakat-comparison-heading] td bdi", text: /8,300/
    assert_equal 225, review.reload.snapshot.fetch("total").to_d
    assert_equal 9000, review.snapshot.dig("cash_summary", "cash").to_d

    review.update!(snapshot: review.snapshot.except("cash_summary"))
    get zakat_review_path(review)
    assert_select "section[aria-labelledby=zakat-comparison-heading] td", text: I18n.t("zakat.comparison.not_saved"), count: 2
  end

  test "lists only accessible records through the assessment date with their native values" do
    @account.balances.create!(date: @date + 1, currency: "USD", balance: 71000, start_cash_balance: 71000)
    property = @user.family.accounts.create!(name: "Dated property", owner: @user, currency: "USD", balance: 82000,
      accountable: Property.new, status: "active")
    property.entries.create!(date: @date - 1, name: "Property valuation", currency: "USD", amount: 36000,
      entryable: Valuation.new(kind: "opening_anchor"))
    future = @user.family.accounts.create!(name: "Later account", owner: @user, currency: "USD", balance: 42000,
      accountable: Depository.new, status: "active")
    future.balances.create!(date: @date + 1, currency: "USD", balance: 42000, start_cash_balance: 42000)
    private_account = accounts(:depository)
    private_account.update!(owner: users(:family_member))
    private_account.balances.where(date: @date, currency: "USD").first_or_create!(balance: 52000, start_cash_balance: 52000)

    get asset_choices_zakat_reviews_path, params: { date: @date.iso8601, locale: "en" }
    assert_response :success
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_select "[data-zakat-records-date=?]", @date.iso8601
    assert_select "label:has(input[data-choice=?])", "account-#{@account.id}", text: /9,000 USD/
    assert_select "label:has(input[data-choice=?])", "account-#{property.id}", text: /36,000 USD.*Last recorded/m
    assert_select "input[data-choice=?]", "account-#{future.id}", count: 0
    assert_select "input[data-choice=?]", "account-#{private_account.id}", count: 0
    assert_no_match(/71,000|82,000/, response.body)

    get asset_choices_zakat_reviews_path, params: { date: (@date + 1).iso8601, locale: "ar" }
    assert_response :success
    assert_select "input[data-choice=?]", "account-#{future.id}"
    assert_includes response.body, I18n.t("zakat.journey.assets.last_record", date: I18n.l(@date - 1, format: :long, locale: :ar), locale: :ar)

    get asset_choices_zakat_reviews_path, params: { date: Date.tomorrow.iso8601 }
    assert_response :bad_request
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    get asset_choices_zakat_reviews_path, params: { date: @date.iso8601 }
    assert_redirected_to root_path
  end

  test "preserves the hawl of cash transferred into a trading account" do
    brokerage, closing = include_brokerage
    @balance.update!(start_cash_balance: 8000, balance: 8000)
    debit = add_transaction(@date - 1, 1000, "Transfer to brokerage")
    credit = add_transaction(@date, -1000, "Transfer from checking", account: brokerage)
    Transfer.create!(outflow_transaction: debit.entryable, inflow_transaction: credit.entryable, status: "confirmed")

    get new_zakat_review_path(locale: :ar)
    assert_response :success
    assert_select "section[data-step=?]", "account-#{brokerage.id}" do
      assert_select "input[name=?][data-zakat-kind]", "accounts[#{brokerage.id}][kind]"
      assert_select "[role=option][data-value=cash]", text: I18n.t("zakat.brokerage_cash", locale: :ar)
    end
    assert_select "input[role=switch][name=?]", "accounts[#{brokerage.id}][cash_available]"
    assert_select "input[name=?]", "accounts[#{brokerage.id}][recent]", count: 0

    @params[:accounts][brokerage.id].delete(:cash_available)
    analyze
    assert_includes response.body, I18n.t("zakat.issues.brokerage_availability", account: brokerage.name)
    assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_response :unprocessable_entity

    @params[:accounts][brokerage.id][:cash_available] = "1"
    @params[:accounts][brokerage.id][:recent] = "1000"
    analyze
    assert_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    review = ZakatReview.find_by!(user: @user)
    assert_equal 225, review.snapshot.fetch("total").to_d
    assert_equal 1000, review.snapshot.fetch("balances").fetch(brokerage.id).to_d
    assert_nil review.answers.dig("accounts", brokerage.id, "recent")

    closing.update!(start_non_cash_balance: 12_000, balance: 13_000)
    get zakat_review_path(review)
    assert_response :success
    assert_select "h2", text: I18n.t("zakat.provisional"), count: 0
    get new_zakat_review_path(from: review.id)
    assert_select "input[role=switch][name=?][checked]", "accounts[#{brokerage.id}][cash_available]", count: 0
  end

  test "starts hawl when a new brokerage deposit first brings the pooled cash to nisab" do
    brokerage, = include_brokerage
    @account.entries.find_by!(name: "Original wages").update!(amount: -8000)
    @balance.update!(start_cash_balance: 8000, balance: 8000)
    add_transaction(@date, -1000, "New cash deposit", account: brokerage)
    @params[:review][:historical_prices] = "#{@date - 1},100"

    analyze
    assert_equal 0, css_select("meter[aria-labelledby=hawl-total-mature]").first["value"].to_d
    assert_equal 9000, css_select("meter[aria-labelledby=hawl-total-pending]").first["value"].to_d
    assert_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_equal 0, ZakatReview.find_by!(user: @user).snapshot.fetch("total").to_d
  end

  test "incorporates trade cash movements and requires evidence for proceeds" do
    brokerage, = include_brokerage(opening_cash: 1000, closing_cash: 800)
    @params[:accounts][brokerage.id][:opening_lots] = "#{@opening},1000"
    add_trade(brokerage, @date - 4, 400, "Buy")
    sale = add_trade(brokerage, @date - 2, -200, "Sell")
    brokerage.entries.create!(date: @date - 1, name: "Portfolio valuation", amount: 15_800, currency: "USD",
      entryable: Valuation.new(kind: "reconciliation"))

    analyze
    assert_includes response.body, I18n.t("zakat.issues.hawl_hawl_unknown")
    refute_includes response.body, I18n.t("zakat.issues.hawl_reconciliation")
    assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_response :unprocessable_entity

    @params[:accounts][brokerage.id][:acquisition_dates] = "#{sale.id},#{sale.date}"
    analyze
    assert_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_equal 240, ZakatReview.find_by!(user: @user).snapshot.fetch("total").to_d
  end

  test "incomplete hawl and missing balance never save a zero estimate" do
    analyze
    @params[:review][:confirmed] = "0"
    assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_response :unprocessable_entity
    @params[:review][:confirmed] = "1"
    @balance.destroy!
    assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_response :unprocessable_entity
  end

  test "saves the signed Jordanian dealer price with manually quoted silver" do
    travel_to @date.in_time_zone.noon
    @user.family.update!(currency: "USD", country: "JO")
    ExchangeRate.create!(from_currency: "JOD", to_currency: "USD", date: @date, rate: "1")
    stub_request(:get, ZakatReview::MetalQuote::Jordan::PAGE)
      .to_return(body: Rails.root.join("test/fixtures/files/zakat_jordan_gold.html").read)

    get new_zakat_review_path(locale: :ar, market: "JO")
    assert_response :success
    path = metal_quotes_zakat_reviews_path(locale: :ar, market: "JO", date: @date.iso8601)
    assert_select "turbo-frame[src=?]", path
    get path
    assert_response :success
    assert_select "a[href=?]", ZakatReview::MetalQuote::Jordan::URL, text: ZakatReview::MetalQuote::Jordan::SOURCE
    token = css_select("input[name='review[metal_quote]']").first["value"]

    silver = { metal: "silver", weight: "600", unit: "g", purity: "100", purity_unit: "percent", purpose: "savings",
      acquisition_method: "purchase", acquired_on: @opening.iso8601 }
    @params[:review] = @params[:review].except(:gold_price).merge(metal_lots: { "0" => silver }, metal_quote: token,
      market: "JO", quote_market: "JO", historical_market: "JO", silver_price: "1")
    analyze
    assert_select "turbo-frame#zakat_metal_prices:not([src]) input[name='review[metal_quote]'][value=?]", token
    assert_difference("ZakatReview.count", 1) { post zakat_reviews_path, params: @params }
    review = ZakatReview.find_by!(user: @user)
    assert_equal 240, review.snapshot.fetch("total").to_d
    assert_equal [ "gold", "silver" ], review.answers.dig("metal_quote", "metals")
    assert_equal "95.0", review.answers["gold_price"]
    assert_equal "1.0", review.answers["silver_price"]
    get zakat_review_path(review)
    assert_select "a[href=?]", ZakatReview::MetalQuote::Jordan::URL
    @user.family.update!(country: "PS", currency: "ILS")
    get zakat_review_path(review)
    assert_select "a[href=?]", ZakatReview::MetalQuote::Jordan::URL
    assert_select "h2", text: I18n.t("zakat.provisional"), count: 0
    assert_equal [ "JO", "USD", BigDecimal("240") ], [ review.reload.answers["market"], review.currency, review.snapshot["total"].to_d ]
    get new_zakat_review_path
    assert_select "input[name='review[market]'][value='international']"
    assert_requested :get, ZakatReview::MetalQuote::Jordan::PAGE, times: 1
  end

  test "shows an indicative quote for a manual market without permitting a verified save" do
    stub_request(:get, ZakatReview::MetalQuote::FEED_URL).to_return(body: {
      unit: "USD per troy ounce", updated: Time.current.iso8601,
      metals: [ { symbol: "XAU", bid: 3110.34768 }, { symbol: "XAG", bid: 31.1034768 } ]
    }.to_json)
    get metal_quotes_zakat_reviews_path(market: "PS")
    assert_response :success
    assert_includes response.body, I18n.t("zakat.local_prices.indicative")
    assert_select "input[name='review[metal_quote]']", count: 0

    @params[:review] = { market: "PS", confirmed: "1", metal_quote: "invalid" }
    assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_response :unprocessable_entity
    assert_includes response.body, I18n.t("zakat.issues.gold_quote")
  end

  test "uses the signed international prices for a new estimate without manual pricing" do
    travel_to @date.in_time_zone.noon
    @user.family.update!(currency: "USD")
    stub_request(:get, ZakatReview::MetalQuote::FEED_URL).to_return(body: {
      unit: "USD per troy ounce", updated: Time.current.iso8601,
      metals: [ { symbol: "XAU", bid: 3110.34768 }, { symbol: "XAG", bid: 31.1034768 } ]
    }.to_json)
    ExchangeRate.insert_all((@opening...@date).map { |day| { from_currency: "XAU", to_currency: "USD", date: day, rate: "3110.34768" } })

    get new_zakat_review_path(locale: :ar)
    assert_select "input[name='review[market]'][value='international']"
    assert_select "#market_trigger", count: 0
    get metal_quotes_zakat_reviews_path(locale: :ar, date: @date.iso8601)
    assert_response :success
    assert_select "[data-zakat-international-prices] dd bdi", text: "100 USD"
    token = css_select("input[name='review[metal_quote]']").first["value"]

    @params[:review] = { confirmed: "1", metal_quote: token }
    analyze
    assert_difference("ZakatReview.count", 1) { post zakat_reviews_path, params: @params }
    saved = ZakatReview.find_by!(user: @user)
    assert_equal ZakatReview::METHOD, saved.method_version
    assert_equal 225, saved.snapshot.fetch("total").to_d
    assert_equal [ "international", "wholesale_bid", "Standard Bullion" ], saved.answers.dig("metal_quote", "records", "gold").values_at("type", "basis", "source")
    get zakat_review_path(saved)
    assert_select "#zakat-comparison-heading", count: 0
  end

  test "refuses access to a stored review after its account is no longer visible" do
    analyze
    post zakat_reviews_path, params: @params
    review = ZakatReview.find_by!(user: @user)
    User.any_instance.stubs(:accessible_accounts).returns(Account.none)
    get zakat_review_path(review)
    assert_response :not_found
    get new_zakat_review_path(from: review.id)
    assert_response :not_found
  end

  test "excludes pending, future, excluded and split-parent entries from imported cash" do
    add_transaction(@opening + 3, -300, "Posted import")
    add_transaction(@opening + 3, -300, "Excluded duplicate", excluded: true)
    add_transaction(@date - 1, -800, "Pending import", extra: { "plaid" => { "pending" => true } })
    add_transaction(Date.tomorrow, -900, "Scheduled income")
    parent = add_transaction(@opening + 4, 300, "Split charge", excluded: true)
    add_transaction(@opening + 4, 200, "Split part one", parent_entry: parent)
    add_transaction(@opening + 4, 100, "Split part two", parent_entry: parent)
    analyze
    assert_select "li", text: /Original wages/
    refute_includes response.body, "Excluded duplicate"
    refute_includes response.body, "Pending import"
    refute_includes response.body, "Scheduled income"
    @params[:review][:fifo_confirmed] = "1"
    assert_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_equal 225, ZakatReview.find_by!(user: @user).snapshot.fetch("total").to_d
  end

  test "renders analyzed savings in Arabic and English" do
    analyze
    assert_select "#hawl-heading", text: I18n.t("zakat.hawl.title", locale: :en)
    @user.update!(locale: "ar")
    analyze
    assert_select "html[dir=rtl]"
    assert_select "#hawl-heading", text: I18n.t("zakat.hawl.title", locale: :ar)
    assert_select "meter[aria-labelledby=hawl-total-mature]"
  end

  test "requires a new confirmation after a history change between analysis and saving" do
    analyze
    add_transaction(@date - 20, 200, "Backdated expense")
    @balance.update!(start_cash_balance: 8800, balance: 8800)
    assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_response :unprocessable_entity
    assert_includes response.body, I18n.t("zakat.hawl.reconfirm")
    analyze
    assert_difference("ZakatReview.count") { post zakat_reviews_path, params: @params }
    assert_equal 220, ZakatReview.find_by!(user: @user).snapshot.fetch("total").to_d
  end

  test "preserves legacy reviews and the silver assessment" do
    answers = { "gold_price" => "100", "quote_source" => "Dated dealer receipt", "confirmed" => "1",
      "silver_grams" => "700", "silver_recent" => "100", "silver_price" => "2", "accounts" => {
        @account.id => { "kind" => "cash", "share" => "100", "recent" => "1000" } } }
    legacy = ZakatReview.new(user: @user, assessment_date: @date, currency: "USD", method_version: ZakatReview::LEGACY_METHOD,
      answers: answers)
    report = ZakatReview::Report.new(legacy, @user)
    assert report.complete?
    assert_equal 230, report.calculation.total
    legacy.update!(snapshot: report.snapshot)
    get zakat_review_path(legacy)
    assert_response :success
    assert_select "#hawl-heading", count: 0
    assert_select "h2", text: I18n.t("zakat.total")
    assert_equal 230, legacy.reload.snapshot.fetch("total").to_d
  end

  test "saves incomplete facts privately and reuses them in a new assessment" do
    @params[:review][:metal_lots] = [ { metal: "gold", weight: "90", unit: "g", purity: "24", purity_unit: "karat", purpose: "savings" } ]
    assert_difference("ZakatReview.count", 1) do
      post zakat_reviews_path, params: @params.merge(save_evidence: "1")
    end
    draft = ZakatReview.find_by!(user: @user)
    assert draft.snapshot["draft"]
    assert_nil draft.snapshot["total"]
    get new_zakat_review_path
    assert_select "input[name='review[metal_lots][0][weight]'][value='90']"
    User.any_instance.stubs(:accessible_accounts).returns(Account.none)
    get zakat_review_path(draft)
    assert_response :not_found
  end

  private
    def analyze
      assert_no_difference("ZakatReview.count") { post zakat_reviews_path, params: @params.merge(preview: "1") }
      assert_response :success
      @params[:reviewed_revision] = css_select("input[name=reviewed_revision]").first["value"]
    end

    def include_brokerage(opening_cash: 0, closing_cash: 1000)
      account = @user.family.accounts.create!(name: "Hawl brokerage", owner: @user, currency: "USD", balance: 10_000 + closing_cash,
        accountable: Investment.new, status: "active")
      account.entries.create!(date: @opening, name: "Opening portfolio", amount: 10_000 + opening_cash,
        currency: "USD", entryable: Valuation.new(kind: "opening_anchor"))
      account.balances.create!(date: @opening, currency: "USD", balance: 10_000 + opening_cash,
        start_cash_balance: opening_cash, start_non_cash_balance: 10_000)
      closing = account.balances.create!(date: @date, currency: "USD", balance: 10_000 + closing_cash,
        start_cash_balance: closing_cash, start_non_cash_balance: 10_000)
      @params[:accounts][account.id] = { kind: "cash", share: "100", cash_available: "1" }
      [ account, closing ]
    end

    def add_trade(account, date, amount, name)
      trade = Trade.new(security: securities(:aapl), qty: amount.positive? ? 1 : -1, price: amount.abs, currency: "USD")
      account.entries.create!(date: date, amount: amount, name: name, currency: "USD", entryable: trade)
    end

    def add_transaction(date, amount, name, account: @account, extra: {}, **attributes)
      account.entries.create!(date: date, amount: amount, name: name, currency: "USD", entryable: Transaction.new(extra: extra), **attributes)
    end
end
