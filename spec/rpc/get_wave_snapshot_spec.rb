# typed: false
# frozen_string_literal: true

require "rails_helper"
require "fulfillment/v1/task_services_pb"

RSpec.describe "Rpc::FulfillmentTaskServiceHandler#get_wave_snapshot" do
  let(:handler) { Rpc::FulfillmentTaskServiceHandler.new }

  it "returns anonymized tasks ordered by cutoff urgency with deterministic zone ids" do
    bin_a = WarehouseBin.create!(bin_code: "BIN-A-01", zone: "Zone-A")
    bin_b = WarehouseBin.create!(bin_code: "BIN-B-01", zone: "Zone-B")
    BinInventory.create!(warehouse_bin: bin_a, sku: "SKU-ALPHA", quantity: 10, reserved_quantity: 0)
    BinInventory.create!(warehouse_bin: bin_b, sku: "SKU-BETA", quantity: 10, reserved_quantity: 0)

    setting = create(:fulfillment_setting, merchant_principal_id: "aaaaaaaa-1111-4222-8333-444444444444")
    urgent_task = create(
      :fulfillment_task,
      fulfillment_setting: setting,
      order_number: "ORD-SECRET-URGENT",
      status: "received",
      same_day_cutoff_at: Time.current - 30.minutes
    )
    create(:fulfillment_task_line, fulfillment_task: urgent_task, sku: "SKU-BETA", quantity: 1)

    later_task = create(
      :fulfillment_task,
      fulfillment_setting: setting,
      order_number: "ORD-SECRET-LATER",
      status: "packing",
      same_day_cutoff_at: Time.current + 4.hours
    )
    create(:fulfillment_task_line, fulfillment_task: later_task, sku: "SKU-ALPHA", quantity: 2)

    create(
      :fulfillment_task,
      fulfillment_setting: setting,
      order_number: "ORD-DONE",
      status: "packed",
      same_day_cutoff_at: Time.current + 1.hour
    )

    response = handler.get_wave_snapshot(
      Fulfillment::V1::GetWaveSnapshotRequest.new(max_tasks: 6),
      nil
    )

    expect(response.total_pending_tasks).to eq(2)
    expect(response.tasks.size).to eq(2)
    expect(response.captured_at.seconds).to be > 0

    expect(response.tasks[0].task_index).to eq(0)
    expect(response.tasks[0].zone_id).to eq(1)
    expect(response.tasks[0].urgency_bias).to eq(1.0)

    expect(response.tasks[1].task_index).to eq(1)
    expect(response.tasks[1].zone_id).to eq(0)
    expect(response.tasks[1].urgency_bias).to be_between(0.4, 0.6)

    wire_bytes = Fulfillment::V1::GetWaveSnapshotResponse.encode(response)
    expect(wire_bytes).not_to include("ORD-SECRET")
    expect(wire_bytes).not_to include("SKU-ALPHA")
    expect(wire_bytes).not_to include("BIN-A-01")
    expect(wire_bytes).not_to include("aaaaaaaa-1111")
  end

  it "clamps max_tasks to the safety bounds and reports total pending honestly" do
    setting = create(:fulfillment_setting)
    4.times do |idx|
      create(
        :fulfillment_task,
        fulfillment_setting: setting,
        status: "received",
        same_day_cutoff_at: Time.current + (idx + 1).hours
      )
    end

    response = handler.get_wave_snapshot(
      Fulfillment::V1::GetWaveSnapshotRequest.new(max_tasks: 1),
      nil
    )

    expect(response.total_pending_tasks).to eq(4)
    expect(response.tasks.size).to eq(2)
  end

  it "returns an empty list when no pending fulfillment tasks exist" do
    response = handler.get_wave_snapshot(
      Fulfillment::V1::GetWaveSnapshotRequest.new(max_tasks: 0),
      nil
    )

    expect(response.total_pending_tasks).to eq(0)
    expect(response.tasks).to be_empty
  end
end
