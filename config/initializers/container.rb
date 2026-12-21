# typed: false

require_relative "../../app/core/container"

Container.register(:fulfillment_setting_repository) { FulfillmentSettingRepository.new }
Container.register(:fulfillment_task_repository) { FulfillmentTaskRepository.new }
Container.register(:stock_reservation_repository) { StockReservationRepository.new }
Container.register(:shipping_label_repository) { ShippingLabelRepository.new }
Container.register(:stock_ledger_repository) { StockLedgerRepository.new }

Container.register(:create_task_service) do
  Fulfillment::CreateTaskService.new(
    setting_repository: Container[:fulfillment_setting_repository],
    task_repository: Container[:fulfillment_task_repository],
    reservation_repository: Container[:stock_reservation_repository],
    time_zone: Rails.configuration.x.platform_time_zone
  )
end
Container.register(:task_queue_service) do
  Fulfillment::TaskQueueService.new(
    task_repository: Container[:fulfillment_task_repository]
  )
end
Container.register(:task_lookup_service) do
  Fulfillment::TaskLookupService.new(
    task_repository: Container[:fulfillment_task_repository]
  )
end
Container.register(:wave_snapshot_service) do
  Fulfillment::WaveSnapshotService.new(
    task_repository: Container[:fulfillment_task_repository]
  )
end

Container.register(:stock_ledger_service) do
  Inventory::StockLedgerService.new(repository: Container[:stock_ledger_repository])
end

Container.register(:order_grpc_client) { Order::GrpcClient.new }
Container.register(:identity_grpc_client) { Identity::GrpcClient.new }

Container.register(:resolve_merchant_service) do
  Merchants::ResolveService.new(
    setting_repository: Container[:fulfillment_setting_repository],
    identity_client: Container[:identity_grpc_client]
  )
end

Container.register(:advance_task_service) do
  Fulfillment::AdvanceTaskService.new(
    task_repository: Container[:fulfillment_task_repository],
    order_client: Container[:order_grpc_client]
  )
end
Container.register(:verify_scan_service) do
  Fulfillment::VerifyScanService.new(
    task_repository: Container[:fulfillment_task_repository],
    advance_task_service: Container[:advance_task_service]
  )
end

Container.register(:generate_shipping_label_service) do
  Labels::GenerateShippingLabelService.new(
    task_repository: Container[:fulfillment_task_repository],
    label_repository: Container[:shipping_label_repository]
  )
end
