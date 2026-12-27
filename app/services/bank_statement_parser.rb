# frozen_string_literal: true

require "csv"

# Reads a bank statement CSV into validated rows. Nothing is saved here: either
# every row is readable and #rows returns them, or Error names the first row
# that is not, so a file never half-imports.
class BankStatementParser
  class Error < StandardError; end

  MAX_BYTES = 5.megabytes
  MAX_ROWS = 5_000
  AMOUNT_FORMAT = /\A-?(?:₹|Rs\.?|INR)?\s*(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?\z/i
  DATE_FORMATS = { /\A\d{4}-\d{2}-\d{2}\z/ => "%Y-%m-%d",
                   %r{\A\d{2}/\d{2}/\d{4}\z} => "%d/%m/%Y",
                   /\A\d{2}-\d{2}-\d{4}\z/ => "%d-%m-%Y" }.freeze
  MAX_AMOUNT = BigDecimal("99999999.99")

  Row = Struct.new(:date, :amount, :description, :reference, keyword_init: true)

  def initialize(content)
    @content = content.to_s
  end

  # Refuses an oversized upload from its reported size, before it is read.
  def self.check_size!(bytes)
    raise Error, "The file is larger than #{MAX_BYTES / 1.megabyte} MB." if bytes > MAX_BYTES
  end

  def rows
    self.class.check_size!(@content.bytesize)

    parsed = read_rows
    raise Error, "The file has no rows." if parsed.empty?

    parsed.map { |row, number| build_row(row, number) }
  end

  private

  # Streams the file and stops as soon as the row limit is passed, so a file of
  # empty rows is refused without being parsed in full. Blank rows count toward
  # the limit but are not returned; numbers match the spreadsheet's.
  def read_rows
    csv = csv_reader
    kept = csv.each_with_index.filter_map do |row, index|
      raise Error, "The file has more than #{MAX_ROWS} rows." if index >= MAX_ROWS

      [row, index + 2] unless row.fields.all?(&:blank?)
    end
    check_headers(csv.headers)
    kept
  rescue CSV::MalformedCSVError
    raise Error, "The file is not valid CSV."
  end

  # A statement can mix line endings, which loses rows without an error unless
  # they are made one kind before CSV reads the file.
  def csv_reader
    CSV.new(utf8_text.gsub(/\r\n?/, "\n"), row_sep: "\n", headers: true,
                                           header_converters: ->(h) { h.to_s.strip.downcase })
  end

  def check_headers(headers)
    missing = %w[date amount] - (headers.is_a?(Array) ? headers : [])
    raise Error, "The file is missing the #{missing.join(' and ')} column." if missing.any?
  end

  def utf8_text
    text = @content.dup.force_encoding(Encoding::UTF_8).delete_prefix("\uFEFF")
    raise Error, "The file is not valid UTF-8 text." unless text.valid_encoding?

    text
  end

  def build_row(row, number)
    Row.new(date: parse_date(row["date"], number),
            amount: parse_amount(row["amount"], number),
            description: (row["description"] || row["narration"]).to_s.strip.presence,
            reference: (row["reference"] || row["ref"] || row["utr"]).to_s.strip.presence)
  end

  def parse_date(value, number)
    text = value.to_s.strip
    format = DATE_FORMATS.find { |pattern, _| pattern.match?(text) }&.last
    Date.strptime(text, format)
  rescue Date::Error, TypeError
    raise Error, "Row #{number}: the date is not readable. Use YYYY-MM-DD or DD/MM/YYYY."
  end

  def parse_amount(value, number)
    text = value.to_s.strip
    raise Error, "Row #{number}: the amount is not readable." unless AMOUNT_FORMAT.match?(text)

    amount = BigDecimal(text.sub(/\A(-?)(?:₹|Rs\.?|INR)?\s*/i, '\\1').delete(","))
    raise Error, "Row #{number}: the amount must not be zero." if amount.zero?
    raise Error, "Row #{number}: the amount is too large." if amount.abs > MAX_AMOUNT

    amount
  end
end
