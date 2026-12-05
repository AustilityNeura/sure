require "application_system_test_case"

class ZakatReviewsTest < ApplicationSystemTestCase
  test "analyzes dated savings, saves the estimate and renders Arabic on a narrow dark layout" do
    stub_request(:get, ZakatReview::MetalQuote::FEED_URL).to_timeout
    user = users(:family_admin)
    user.update!(locale: "en", preferences: user.preferences.to_h.merge("preview_features_enabled" => true))
    user.mark_release_seen!(Sure.version.to_release_tag)
    user.family.update!(currency: "USD")
    date = Date.new(2024, 6, 1)
    opening = Date.new(2023, 5, 1)
    account = user.family.accounts.create!(name: "Hawl savings", owner: user, currency: "USD", balance: 15_000,
      accountable: Depository.new, status: "active")
    account.entries.create!(date: opening, name: "Opening cash", amount: 0, currency: "USD", entryable: Valuation.new(kind: "opening_anchor"))
    account.entries.create!(date: opening + 1, name: "Old savings", amount: -12_000, currency: "USD", entryable: Transaction.new)
    account.entries.create!(date: date - 2, name: "Gift", amount: -3_000, currency: "USD", entryable: Transaction.new)
    account.balances.create!(date: date, currency: "USD", balance: 15_000, start_cash_balance: 15_000)
    later = user.family.accounts.create!(name: "Later savings", owner: user, currency: "USD", balance: 7_000,
      accountable: Depository.new, status: "active")
    later.balances.create!(date: date + 1, currency: "USD", balance: 7_000, start_cash_balance: 7_000)
    other = user.family.accounts.create!(name: "Other savings", owner: user, currency: "USD", balance: 90_000,
      accountable: Depository.new, status: "active")
    other.balances.create!(date: date, currency: "USD", balance: 90_000, start_cash_balance: 90_000)
    ExchangeRate.insert_all((opening..date).map { |day| { from_currency: "XAU", to_currency: "USD", date: day, rate: "3110.34768" } })
    ExchangeRate.create!(from_currency: "XAG", to_currency: "USD", date: date, rate: "31.1034768")
    sign_in user
    visit root_path
    click_link I18n.t("zakat.title", locale: :en)
    assert_current_path zakat_reviews_path, wait: 45
    click_link I18n.t("zakat.start", locale: :en)
    assert_current_path new_zakat_review_path, wait: 45
    find("input[name=assessment_date]").set(date)
    assert_selector "[data-zakat-international-prices] bdi", text: "100 USD"
    assert_no_selector "#market_trigger"
    assert_no_selector "input[name='review[gold_price]']"
    click_button I18n.t("zakat.journey.next", locale: :en)
    within "section[data-step=assets] [data-zakat-records-date='#{date.iso8601}']" do
      assert_no_text "Later savings"
      assert_text "Other savings"
      find("label", text: /Hawl savings.*15,000 USD/m).click
    end
    click_button I18n.t("zakat.journey.next", locale: :en)
    within "section[data-step='account-#{account.id}']" do
      find("button[aria-haspopup=listbox]").click
      find("[role=option][data-value=cash]").click
    end
    click_button I18n.t("zakat.journey.next", locale: :en)
    click_button I18n.t("zakat.journey.review.analyze", locale: :en)

    assert_selector "#hawl-heading", text: I18n.t("zakat.hawl.title", locale: :en), wait: 45
    within "section[aria-labelledby=hawl-heading]" do
      assert_selector "meter[aria-labelledby=hawl-total-mature][value='12000.0']"
      assert_selector "meter[aria-labelledby=hawl-total-pending][value='3000.0']"
      find("summary", text: /Hawl savings/i).click
      assert_text "Old savings"
      assert_text "Gift"
    end
    find("label", text: I18n.t("zakat.workspace.confirm_short", locale: :en)).click
    click_button I18n.t("zakat.calculate", locale: :en)
    assert_current_path %r{\A/zakat_reviews/[0-9a-f-]+\z}, wait: 45
    assert_selector "h2", text: I18n.t("zakat.coverage.subtotal", locale: :en), wait: 45
    review = ZakatReview.find_by!(user: user)
    assert_equal 300, review.snapshot.fetch("total").to_d

    user.update!(locale: "ar")
    page.current_window.resize_to(410, 900)
    visit root_path
    within "nav[data-viewport-target='bottomNav']" do
      click_link I18n.t("zakat.title", locale: :ar)
    end
    assert_current_path zakat_reviews_path, wait: 45
    visit new_zakat_review_path(locale: :ar)
    find("input[name=assessment_date]").set(date)
    click_button I18n.t("zakat.journey.next", locale: :ar)
    assert_selector "html[dir=rtl]"
    within "section[data-step=assets] [data-zakat-records-date='#{date.iso8601}']" do
      assert_text "Hawl savings"
      assert_no_text "Later savings"
      assert evaluate_script("document.querySelector('[data-zakat-records-date]').scrollWidth <= document.querySelector('[data-zakat-records-date]').clientWidth")
    end

    visit zakat_review_path(review)
    page.execute_script("document.documentElement.dataset.theme = 'dark'")
    assert_selector "html[dir=rtl][data-theme=dark]"
    find("#zakat-hawl-details > summary").click
    assert_selector "#hawl-heading", text: I18n.t("zakat.hawl.title", locale: :ar)
    assert evaluate_script("document.querySelector('#hawl-heading').parentElement.scrollWidth <= document.querySelector('#hawl-heading').parentElement.clientWidth")
  end
end
