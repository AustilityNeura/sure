class ZakatReview::DatedAssets
  Row = Data.define(:account, :date, :amount, :cash, :holdings)

  def initialize(accounts:, date:)
    @accounts = accounts
    @date = date
  end

  def rows
    balances = latest_balances
    valuations = latest_valuations
    without_amount = @accounts.reject { |account| balances.key?(account.id) || valuations.key?(account.id) }
    recorded_ids = entries(without_amount).distinct.pluck(:account_id).to_set

    @accounts.filter_map do |account|
      balance = balances[account.id]
      valuation = valuations[account.id]
      if valuation && (!balance || valuation.date > balance.date)
        Row.new(account: account, date: valuation.date, amount: valuation.amount, cash: nil, holdings: nil)
      elsif balance
        cash = balance.end_cash_balance if account.investment?
        holdings = balance.end_non_cash_balance if account.investment?
        Row.new(account: account, date: balance.date, amount: balance.end_balance, cash: cash, holdings: holdings)
      elsif recorded_ids.include?(account.id)
        Row.new(account: account, date: nil, amount: nil, cash: nil, holdings: nil)
      end
    end
  end

  private
    def entries(accounts)
      Entry.where(account: accounts, date: ..@date, excluded: false)
        .excluding_pending.excluding_split_parents
    end

    def latest_balances
      Balance.where(account: @accounts, date: ..@date).joins(:account)
        .where("balances.currency = accounts.currency")
        .select("DISTINCT ON (balances.account_id) balances.*")
        .order(:account_id, date: :desc).index_by(&:account_id)
    end

    def latest_valuations
      accounts = @accounts.reject { |account| account.depository? || account.investment? }
      entries(accounts).where(entryable_type: "Valuation").joins(:account)
        .where("entries.currency = accounts.currency")
        .select("DISTINCT ON (entries.account_id) entries.*")
        .order(:account_id, date: :desc, id: :desc).index_by(&:account_id)
    end
end
