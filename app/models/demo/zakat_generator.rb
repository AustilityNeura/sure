require "yaml"

class Demo::ZakatGenerator
  ACCOUNT_TYPES = { "Depository" => Depository, "Property" => Property, "Vehicle" => Vehicle }.freeze

  def initialize(password: nil)
    @password = password
    @dataset = YAML.safe_load_file(Rails.root.join("db/seeds/zakat_demo.yml"))
    @currency = @dataset.fetch("user").fetch("currency")
  end

  def generate!
    raise "Use a development or test database for the Zakat demo" unless Rails.env.development? || Rails.env.test?

    ActiveRecord::Base.transaction do
      User.lock_first_user_role!
      user = demo_user
      accounts = @dataset.fetch("accounts").transform_values { |data| create_account(user, data) }
      reports = @dataset.fetch("reports")
      create_prices(reports.map { |data| Date.iso8601(data.fetch("date")) })
      reports.map { |data| save_report(user, accounts, data) }
    end
  end

  private
    def demo_user
      data = @dataset.fetch("user")
      email = data.fetch("email")
      user = User.find_by_email_with_legacy_fallback(email)
      if user
        unless user.family.currency == @currency && user.preview_features_enabled?
          raise "The demo email already belongs to an account with different settings"
        end

        return user
      end

      raise "Set ZAKAT_DEMO_PASSWORD to at least 8 characters" if @password.to_s.length < 8

      family = Family.create!(currency: @currency, locale: data.fetch("locale"))
      family.users.create!(email: email, password: @password, first_name: data.fetch("first_name"),
        locale: data.fetch("locale"), role: :admin, onboarded_at: Time.current, preferences: { "preview_features_enabled" => true })
    end

    def create_account(user, data)
      type = ACCOUNT_TYPES.fetch(data.fetch("type"))
      balances = data.fetch("balances")
      account = user.family.accounts.find_or_create_by!(owner: user, name: data.fetch("name")) do |record|
        record.accountable = type.new
        record.currency = @currency
        record.balance = balances.max_by { |date, _| date }.last
        record.status = "active"
      end
      unless account.accountable_type == type.name && account.currency == @currency
        raise "Existing account #{account.name} uses a different type or currency"
      end

      data.fetch("entries").each do |entry|
        account.entries.find_or_create_by!(date: Date.iso8601(entry.fetch("date")), name: entry.fetch("name"), currency: @currency) do |record|
          record.amount = entry.fetch("amount")
          record.entryable = case entry.fetch("type")
          when "transaction" then Transaction.new
          when "opening_anchor" then Valuation.new(kind: "opening_anchor")
          else raise "Unknown demo entry type #{entry.fetch("type")}"
          end
        end
      end
      balances.each do |date, amount|
        account.balances.find_or_create_by!(date: Date.iso8601(date), currency: @currency) do |record|
          record.balance = amount
          if account.depository?
            record.start_cash_balance = amount
          else
            record.start_non_cash_balance = amount
          end
        end
      end
      account
    end

    def create_prices(report_dates)
      prices = @dataset.fetch("prices")
      observations = {
        "XAU" => [ (Date.iso8601(prices.fetch("gold_from"))..report_dates.max).to_a, prices.fetch("gold_per_ounce") ],
        "XAG" => [ report_dates, prices.fetch("silver_per_ounce") ]
      }
      observations.each do |symbol, (dates, amount)|
        rows = dates.map { |date| { from_currency: symbol, to_currency: @currency, date: date, rate: amount } }
        ExchangeRate.insert_all(rows, unique_by: %i[from_currency to_currency date])
        if ExchangeRate.where(from_currency: symbol, to_currency: @currency, date: dates).where.not(rate: amount).exists?
          raise "Existing #{symbol} prices differ from the dataset. Import into a local demo database with compatible prices."
        end
      end
    end

    def save_report(user, accounts, data)
      date = Date.iso8601(data.fetch("date"))
      selections = data.fetch("accounts").to_h do |key|
        [ accounts.fetch(key).id, { "kind" => @dataset.fetch("accounts").fetch(key).fetch("treatment"), "share" => "100" } ]
      end
      market = ZakatReview::MetalQuote::INTERNATIONAL
      quote = ZakatReview::MetalQuote.international(currency: @currency, date: date)
      answers = ZakatReview::MetalQuote.apply({ "accounts" => selections, "confirmed" => "1" },
        quote: quote, market: market, currency: @currency, date: date)
      review = ZakatReview.new(user: user, assessment_date: date, currency: @currency, method_version: ZakatReview::METHOD, answers: answers)
      report = ZakatReview::Report.new(review, user)
      unless report.complete? && report.calculation.total == data.fetch("total")
        raise "Demo report for #{date} did not match the expected total of #{data.fetch("total")} #{@currency}"
      end

      existing = ZakatReview.where(user: user, assessment_date: date, currency: @currency, method_version: ZakatReview::METHOD)
        .find { |candidate| candidate.snapshot["revision"] == report.revision }
      return existing if existing

      review.update!(snapshot: report.snapshot)
      review
    end
end
