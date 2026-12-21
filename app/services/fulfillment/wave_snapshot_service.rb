# typed: strict
# frozen_string_literal: true

module Fulfillment
  class WaveSnapshotService < BaseService
    extend T::Sig

    DEFAULT_MAX_TASKS = 6
    MIN_TASKS = 2
    MAX_TASKS = 16
    URGENCY_HORIZON_SECONDS = 28_800.0
    UNMAPPED_ZONE = "__unmapped__"

    class AnonymizedWaveTaskData < T::Struct
      const :task_index, Integer
      const :zone_id, Integer
      const :urgency_bias, Float
    end

    class WaveSnapshotData < T::Struct
      const :tasks, T::Array[AnonymizedWaveTaskData]
      const :total_pending_tasks, Integer
      const :captured_at, Time
    end

    sig { returns(FulfillmentTaskRepositoryInterface) }
    attr_reader :task_repository

    sig { params(task_repository: FulfillmentTaskRepositoryInterface).void }
    def initialize(
      task_repository: T.let(Container[:fulfillment_task_repository], FulfillmentTaskRepositoryInterface)
    )
      super()
      @task_repository = task_repository
    end

    sig { params(max_tasks: Integer, now: Time).returns(BaseService::Result) }
    def call(max_tasks: DEFAULT_MAX_TASKS, now: Time.current.utc)
      capped = clamp_max_tasks(max_tasks)
      total_pending = task_repository.count_pending_wave_tasks
      records = task_repository.pending_wave_tasks(limit: capped)

      skus = records.flat_map { |task| task.fulfillment_task_lines.filter_map(&:sku) }
      sku_zones = task_repository.zones_for_skus(skus: skus)

      resolved_zones = records.map { |task| primary_zone_for(task, sku_zones) }
      zone_ids = build_zone_index(resolved_zones)

      nodes = records.each_with_index.map do |task, index|
        zone_name = T.must(resolved_zones[index])
        AnonymizedWaveTaskData.new(
          task_index: index,
          zone_id: T.must(zone_ids[zone_name]),
          urgency_bias: urgency_bias_for(T.must(task.same_day_cutoff_at), now)
        )
      end

      success(
        WaveSnapshotData.new(
          tasks: nodes,
          total_pending_tasks: total_pending,
          captured_at: now
        )
      )
    end

    private

    sig { params(requested: Integer).returns(Integer) }
    def clamp_max_tasks(requested)
      return DEFAULT_MAX_TASKS if requested <= 0

      requested.clamp(MIN_TASKS, MAX_TASKS)
    end

    sig { params(task: FulfillmentTask, sku_zones: T::Hash[String, String]).returns(String) }
    def primary_zone_for(task, sku_zones)
      line_zones = task.fulfillment_task_lines.filter_map do |line|
        sku = line.sku
        sku.nil? ? nil : sku_zones[sku]
      end
      return UNMAPPED_ZONE if line_zones.empty?

      counts = line_zones.tally
      T.must(counts.max_by { |zone_name, count| [ count, -zone_name.bytes.first.to_i, zone_name ] }&.first)
    end

    sig { params(zone_names: T::Array[String]).returns(T::Hash[String, Integer]) }
    def build_zone_index(zone_names)
      index = T.let({}, T::Hash[String, Integer])
      zone_names.uniq.sort.each_with_index do |zone_name, idx|
        index[zone_name] = idx
      end
      index
    end

    sig { params(cutoff: T.any(Time, ActiveSupport::TimeWithZone), now: Time).returns(Float) }
    def urgency_bias_for(cutoff, now)
      remaining = cutoff.to_f - now.to_f
      return 1.0 if remaining <= 0.0
      return 0.0 if remaining >= URGENCY_HORIZON_SECONDS

      (1.0 - (remaining / URGENCY_HORIZON_SECONDS)).round(4).to_f
    end
  end
end
