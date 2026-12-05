require "nokogiri"

class ZakatReview::MetalQuote::Jordan
  SOURCE = "Al Lahham Jewelry · Jordanian Jewelers Syndicate bulletin"
  URL = "https://allahhamjewelry.com/#prices"
  PAGE = "https://allahhamjewelry.com/"
  CURRENCY = "JOD"
  ZONE = "Asia/Amman"

  extend SslConfigurable

  def self.fetch
    response = Faraday.new(ssl: faraday_ssl_options) do |client|
      client.options.open_timeout = 2
      client.options.timeout = 3
      client.response :raise_error
    end.get(PAGE)
    return [] unless response.body.bytesize <= 1_500_000

    parse(response.body)
  rescue Faraday::Error
    []
  end

  def self.parse(html)
    section = Nokogiri::HTML(html, nil, "UTF-8").at_css("section#prices")
    return [] unless section

    table = section.at_css("table")
    return [] unless table && table.css("thead th").map { |cell| cell.text.strip } == %w[العيار] + [ "سعر البيع", "سعر الشراء" ]

    stamp = section.css("span").find { |span| span.text.strip == "آخر تحديث:" }&.next_element&.text
    local_date = normalized_time(stamp)
    return [] unless local_date && section.text.match?(/الدينار الأردني\s*JOD/)

    rows = table.css("tbody tr").map { |row| row.css("td").map { |cell| cell.text.strip } }
    pure = rows.select { |cells| cells.first == "24K" }
    return [] unless pure.one? && pure.first.size == 3

    ask, bid = pure.first.drop(1).map { |value| BigDecimal(value, exception: false) }
    return [] unless ask&.finite? && bid&.finite? && bid.positive? && bid <= ask

    [ { "market" => "JO", "metal" => "gold", "purity" => "24", "unit" => "g", "currency" => CURRENCY,
        "basis" => "dealer_buy", "type" => "local", "quality" => "published", "historical" => false,
        "date" => local_date.to_date.iso8601, "quoted_at" => local_date.utc.iso8601,
        "source" => SOURCE, "source_url" => URL, "amount" => bid.to_s("F") } ]
  rescue ArgumentError
    []
  end

  private_class_method def self.normalized_time(stamp)
    text = stamp.to_s.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789").delete("\u200f\u200e")
    fields = /\A\s*(\d{1,2})\/(\d{1,2})\/(\d{4})،\s*(\d{1,2}):(\d{2})\s*([صم])\s*\z/.match(text)
    return unless fields

    day, month, year, hour, minute = fields.captures.first(5).map(&:to_i)
    return unless Date.valid_date?(year, month, day) && hour.between?(1, 12) && minute.between?(0, 59)

    Time.find_zone!(ZONE).local(year, month, day, (hour % 12) + (fields[6] == "م" ? 12 : 0), minute)
  end
end
