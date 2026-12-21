# typed: strict
# frozen_string_literal: true

require "fulfillment/v1/task_services_pb"

module Rpc
  class FulfillmentTaskServiceHandler < Fulfillment::V1::FulfillmentTaskService::Service
    extend T::Sig

    AWB_TAKEN = "that tracking number is already on another parcel"
    NO_MERCHANT = "no merchant in this warehouse is linked to that principal"

    sig { void }
    def initialize
      super
    end

    sig do
      params(
        req: Fulfillment::V1::CreateFulfillmentTaskRequest,
        _call: T.nilable(GRPC::ActiveCall::SingleReqView)
      ).returns(Fulfillment::V1::CreateFulfillmentTaskResponse)
    end
    def create_fulfillment_task(req, _call)
      Rpc::StringLimits.refuse_longer!("order_number", [ req.order_number ], StockOperation::MAX_ORDER_NUMBER_LENGTH)
      Rpc::StringLimits.refuse_longer!("lines.sku", req.lines.map(&:sku), StockOperation::MAX_SKU_LENGTH)

      setting = setting_for(req.merchant_principal_id)
      return refuse_create("UNKNOWN_MERCHANT", NO_MERCHANT) unless setting

      lines = req.lines.map do |line|
        Fulfillment::CreateTaskForm::LineInput.new(sku: line.sku, quantity: line.quantity)
      end
      form = Fulfillment::CreateTaskForm.new(order_number: req.order_number, lines: lines)

      service = T.let(Container[:create_task_service], Fulfillment::CreateTaskService)
      result = service.call(merchant_principal_id: setting.merchant_principal_id, form: form)

      return refuse_create("VALIDATION_FAILED", result.error.to_s) unless result.success?

      data = T.cast(result.data, Fulfillment::CreateTaskService::ResultData)

      Fulfillment::V1::CreateFulfillmentTaskResponse.new(
        success: true,
        task_id: data.id.to_s,
        already_created: data.already_created
      )
    end

    sig do
      params(
        req: Fulfillment::V1::CancelFulfillmentTaskRequest,
        _call: T.nilable(GRPC::ActiveCall::SingleReqView)
      ).returns(Fulfillment::V1::CancelFulfillmentTaskResponse)
    end
    def cancel_fulfillment_task(req, _call)
      setting = setting_for(req.merchant_principal_id)
      return refuse_cancel("UNKNOWN_MERCHANT", NO_MERCHANT) unless setting

      task_id = Kinetix::IntegerParam.id(req.task_id)
      return refuse_cancel("UNKNOWN_TASK", "task_id is not a number this warehouse could have issued") unless task_id

      principal = setting.merchant_principal_id
      repository = T.let(Container[:fulfillment_task_repository], FulfillmentTaskRepositoryInterface)
      task = repository.find_by_id(merchant_principal_id: principal, id: task_id)
      return refuse_cancel("UNKNOWN_TASK", "no task with that id belongs to this merchant") unless task

      return already_cancelled(task) if task.status == "cancelled"

      repository.update_status(merchant_principal_id: principal, task_id: task_id, status: "cancelled")

      Fulfillment::V1::CancelFulfillmentTaskResponse.new(success: true, already_cancelled: false)
    end

    sig do
      params(
        req: Fulfillment::V1::RecordCourierAwbRequest,
        _call: T.nilable(GRPC::ActiveCall::SingleReqView)
      ).returns(Fulfillment::V1::RecordCourierAwbResponse)
    end
    def record_courier_awb(req, _call)
      Rpc::StringLimits.refuse_longer!("awb_number", [ req.awb_number ], ShippingLabel::MAX_AWB_LENGTH)

      setting = setting_for(req.merchant_principal_id)
      return refuse_awb("UNKNOWN_MERCHANT", NO_MERCHANT) unless setting

      if req.awb_number.strip.empty?
        return refuse_awb("BLANK_AWB", "awb_number is required: a parcel is not labelled with nothing")
      end

      task_id = Kinetix::IntegerParam.id(req.fulfillment_task_id)
      unless task_id
        return refuse_awb("UNKNOWN_TASK", "fulfillment_task_id is not a number this warehouse could have issued")
      end

      repository = T.let(Container[:fulfillment_task_repository], FulfillmentTaskRepositoryInterface)
      task = repository.find_by_id(merchant_principal_id: setting.merchant_principal_id, id: task_id)
      return refuse_awb("UNKNOWN_TASK", "no task with that id belongs to this merchant") unless task

      existing = task.shipping_label

      if existing&.awb_number == req.awb_number
        return Fulfillment::V1::RecordCourierAwbResponse.new(accepted: true, already_recorded: true)
      end

      if existing
        existing.update!(awb_number: req.awb_number)
      else
        task.create_shipping_label!(awb_number: req.awb_number, reprint_count: 0)
      end

      Fulfillment::V1::RecordCourierAwbResponse.new(accepted: true, already_recorded: false)
    rescue ActiveRecord::RecordNotUnique
      refuse_awb("AWB_REFUSED", AWB_TAKEN)
    rescue ActiveRecord::RecordInvalid => e
      raise unless e.record&.errors&.of_kind?(:awb_number, :taken)

      refuse_awb("AWB_REFUSED", AWB_TAKEN)
    end

    sig do
      params(
        req: Fulfillment::V1::GetWaveSnapshotRequest,
        _call: T.nilable(GRPC::ActiveCall::SingleReqView)
      ).returns(Fulfillment::V1::GetWaveSnapshotResponse)
    end
    def get_wave_snapshot(req, _call)
      service = T.let(Container[:wave_snapshot_service], Fulfillment::WaveSnapshotService)
      result = service.call(max_tasks: req.max_tasks)
      data = T.cast(result.data, Fulfillment::WaveSnapshotService::WaveSnapshotData)

      Fulfillment::V1::GetWaveSnapshotResponse.new(
        tasks: data.tasks.map do |node|
          Fulfillment::V1::AnonymizedWaveTask.new(
            task_index: node.task_index,
            zone_id: node.zone_id,
            urgency_bias: node.urgency_bias
          )
        end,
        total_pending_tasks: data.total_pending_tasks,
        captured_at: Google::Protobuf::Timestamp.new(
          seconds: data.captured_at.to_i,
          nanos: data.captured_at.nsec
        )
      )
    end

    private

    sig { params(principal_id: String).returns(T.nilable(FulfillmentSetting)) }
    def setting_for(principal_id)
      T.let(Container[:fulfillment_setting_repository], FulfillmentSettingRepositoryInterface)
       .find_by_principal_id(principal_id)
    end

    sig { params(_task: FulfillmentTask).returns(Fulfillment::V1::CancelFulfillmentTaskResponse) }
    def already_cancelled(_task)
      Fulfillment::V1::CancelFulfillmentTaskResponse.new(success: true, already_cancelled: true)
    end

    sig { params(code: String, message: String).returns(Fulfillment::V1::CreateFulfillmentTaskResponse) }
    def refuse_create(code, message)
      Fulfillment::V1::CreateFulfillmentTaskResponse.new(
        success: false,
        task_id: "",
        already_created: false,
        error: Common::V1::ErrorDetail.new(error_code: code, message: message)
      )
    end

    sig { params(code: String, message: String).returns(Fulfillment::V1::RecordCourierAwbResponse) }
    def refuse_awb(code, message)
      Fulfillment::V1::RecordCourierAwbResponse.new(
        accepted: false,
        already_recorded: false,
        error: Common::V1::ErrorDetail.new(error_code: code, message: message)
      )
    end

    sig { params(code: String, message: String).returns(Fulfillment::V1::CancelFulfillmentTaskResponse) }
    def refuse_cancel(code, message)
      Fulfillment::V1::CancelFulfillmentTaskResponse.new(
        success: false,
        already_cancelled: false,
        error: Common::V1::ErrorDetail.new(error_code: code, message: message)
      )
    end
  end
end
