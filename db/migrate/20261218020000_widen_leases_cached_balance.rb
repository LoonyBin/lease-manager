# frozen_string_literal: true

# cached_balance holds a sum of invoice balances, which can exceed what any
# single amount column (decimal(10,2)) holds.
class WidenLeasesCachedBalance < ActiveRecord::Migration[8.1]
  def up
    change_column :leases, :cached_balance, :decimal, precision: nil, scale: nil, default: "0.0", null: false
  end

  def down
    change_column :leases, :cached_balance, :decimal, precision: 10, scale: 2, default: "0.0", null: false
  end
end
