# frozen_string_literal: true
module Kennel
  module Models
    class Dashboard < Record
      include TemplateVariables
      include TagsValidation

      READONLY_ATTRIBUTES = superclass::READONLY_ATTRIBUTES + [
        :author_handle, :author_name, :modified_at, :deleted_at, :url, :is_read_only, :notify_list, :restricted_roles,
        :experience_type
      ]
      TRACKING_FIELD = :description
      REQUEST_DEFAULTS = {
        style: { line_width: "normal", palette: "dog_classic", line_type: "solid" }
      }.freeze
      WIDGET_DEFAULTS = {
        "timeseries" => {
          legend_size: "0",
          markers: [],
          legend_columns: [
            "avg",
            "min",
            "max",
            "value",
            "sum"
          ],
          legend_layout: "auto",
          yaxis: {
            include_zero: true,
            label: "",
            scale: "linear",
            min: "auto",
            max: "auto"
          },
          time: {},
          title_align: "left",
          title_size: "16"
        },
        "note" => {
          show_tick: false,
          tick_edge: "left",
          tick_pos: "50%",
          text_align: "left",
          has_padding: true,
          background_color: "white",
          font_size: "14"
        },
        "query_value" => {
          time: {},
          title_align: "left",
          title_size: "16"
        },
        "free_text" => {
          font_size: "auto"
        },
        "check_status" => {
          title_align: "left",
          title_size: "16"
        },
        "slo" => {
          global_time_target: "0",
          title_align: "left",
          title_size: "16"
        },
        "query_table" => {
          title_align: "left",
          title_size: "16"
        }
      }.freeze
      SUPPORTED_DEFINITION_OPTIONS = [:events, :markers, :precision].freeze

      DEFAULTS = {
        template_variable_presets: nil
      }.freeze

      TAG_PREFIX = /^team:/

      settings(
        :title, :description, :definitions, :widgets, :layout_type, :template_variable_presets, :reflow_type,
        :tags, :tabs, :default_timeframe
      )

      defaults(
        description: -> { "" },
        definitions: -> { [] },
        widgets: -> { [] },
        template_variable_presets: -> { DEFAULTS.fetch(:template_variable_presets) },
        reflow_type: -> { layout_type == "ordered" ? "auto" : nil },
        tags: -> { project.tags },
        tabs: -> { nil },
        default_timeframe: -> { nil }
      )

      class << self
        def api_resource
          "dashboard"
        end

        def normalize(expected, actual)
          super

          ignore_default expected, actual, DEFAULTS
          ignore_default expected, actual, reflow_type: "auto" if expected[:layout_type] == "ordered"

          actual[:tabs]&.each { |t| t.delete :id } # we never want to update or compare tab ids, see api.rb
          reference_widget_ids(expected, actual)

          widgets_pairs(expected, actual).each do |pair|
            pair.each { |w| sort_conditional_formats w }
            ignore_widget_defaults(*pair)
            ignore_request_defaults(*pair)
            pair[1]&.delete :id # ids change on every update so we always discard them
          end
        end

        private

        # datadog resolves "@1" in tab widget_ids to the first top-level widget, but returns real ids,
        # so show real ids as "@N" where expected uses "@N" to avoid a diff
        def reference_widget_ids(expected, actual)
          return unless (expected_tabs = expected[:tabs]) && (actual_tabs = actual[:tabs])
          widget_id_to_ref = {}
          actual[:widgets].each_with_index { |w, i| widget_id_to_ref[w[:id]] = "@#{i + 1}" }

          actual_tabs.each_with_index do |tab, i|
            expected_ids = expected_tabs.dig(i, :widget_ids) || []
            next unless (ids = tab[:widget_ids])
            tab[:widget_ids] = ids.each_with_index.map do |id, j|
              expected_ids[j].to_s.start_with?("@") ? widget_id_to_ref.fetch(id, id) : id
            end
          end
        end

        # conditional_formats ordering is randomly changed by datadog, compare a stable ordering
        def sort_conditional_formats(widget)
          if (formats = widget&.dig(:definition, :conditional_formats))
            widget[:definition][:conditional_formats] = formats.sort_by(&:hash)
          end
        end

        def ignore_widget_defaults(expected, actual)
          types = [expected&.dig(:definition, :type), actual&.dig(:definition, :type)].uniq.compact
          return unless types.size == 1
          return unless (defaults = WIDGET_DEFAULTS[types.first])
          ignore_default expected&.[](:definition) || {}, actual&.[](:definition) || {}, defaults
        end

        # discard styles/conditional_formats/aggregator if nothing would change when we applied (both are default or nil)
        def ignore_request_defaults(expected, actual)
          a_r = actual&.dig(:definition, :requests) || []
          e_r = expected&.dig(:definition, :requests) || []
          ignore_defaults e_r, a_r, REQUEST_DEFAULTS
        end

        def ignore_defaults(expected, actual, defaults)
          [expected.size, actual.size].max.times do |i|
            ignore_default expected[i] || {}, actual[i] || {}, defaults
          end
        end

        # expand nested widgets into expected/actual pairs for default resolution
        # [a, e] -> [[a-w, e-w], [a-w1-w1, e-w1-w1], ...]
        def widgets_pairs(*pair)
          result = [pair.map { |d| d[:widgets] || [] }]
          slots = result[0].map(&:size).max
          slots.times do |i|
            nested = pair.map { |d| d.dig(:widgets, i, :definition, :widgets) || [] }
            result << nested if nested.any?(&:any?)
          end
          result.flat_map { |a, e| [a.size, e.size].max.times.map { |i| [a[i], e[i]] } }
        end
      end

      def build_json
        all_widgets = render_definitions(definitions) + widgets
        expand_q all_widgets
        json = super.merge(
          layout_type: layout_type,
          title: "#{title}#{LOCK}",
          description: description,
          template_variables: render_template_variables,
          template_variable_presets: template_variable_presets,
          widgets: all_widgets,
          tags: tags.grep(TAG_PREFIX)
        )

        if (value = tabs)
          json[:tabs] = value
        end

        if (value = default_timeframe)
          json[:default_timeframe] = value
        end

        json[:reflow_type] = reflow_type if reflow_type # setting nil breaks create with "ordered"

        json
      end

      def self.url(id)
        Utils.path_to_url "/dashboard/#{id}"
      end

      def self.parse_url(url)
        url[/\/dashboard\/([a-z\d-]+)/, 1]
      end

      def resolve_linked_tracking_ids!(id_map, **args)
        widgets = as_json[:widgets].flat_map { |w| [w, *w.dig(:definition, :widgets) || []] }
        widgets.each do |widget|
          next unless (definition = widget[:definition])
          case definition[:type]
          when "uptime"
            if (ids = definition[:monitor_ids])
              definition[:monitor_ids] = ids.map do |id|
                resolve(id, :monitor, id_map, **args) || id
              end
            end
          when "alert_graph"
            if (id = definition[:alert_id])
              resolved = resolve(id, :monitor, id_map, **args) || id
              definition[:alert_id] = resolved.to_s # even though it's a monitor id
            end
          when "slo"
            if (id = definition[:slo_id])
              definition[:slo_id] = resolve(id, :slo, id_map, **args) || id
            end
          when "timeseries"
            definition[:requests]&.each do |request|
              request[:queries]&.each do |query|
                if query[:data_source] == "slo" && (slo_id = query[:slo_id])
                  query[:slo_id] = resolve(slo_id, :slo, id_map, **args) || slo_id
                end
              end
            end
          end
        end
      end

      def allowed_update_error(actual)
        actual_type = actual[:layout_type]
        return if actual_type == layout_type
        "cannot update layout_type from #{actual_type} to #{layout_type}"
      end

      private

      # creates queries from metadata to avoid having to keep q and expression in sync
      #
      # {q: :metadata, metadata: [{expression: "sum:bar", alias_name: "foo"}, ...], }
      # -> {q: "sum:bar, ...", metadata: ..., }
      def expand_q(widgets)
        widgets = widgets.flat_map { |w| w.dig(:definition, :widgets) || w } # expand groups
        widgets.each do |w|
          w.dig(:definition, :requests)&.each do |request|
            next unless request.is_a?(Hash) && request[:q] == :metadata
            request[:q] = request.fetch(:metadata).map { |m| m.fetch(:expression) }.join(", ")
          end
        end
      end

      def validate_json(data)
        super

        # Avoid diff from datadog presets sorting.
        presets = data[:template_variable_presets]
        if presets && presets != presets.sort_by { |p| p[:name] }
          invalid! :template_variable_presets_must_be_sorted, "template_variable_presets must be sorted by name"
        end

        # users should never set widget ids, if it happened then they did not use `import`
        widgets = data[:widgets].flat_map { |w| [w, *w.dig(:definition, :widgets) || []] }
        if (ids = widgets.filter_map { |w| w[:id] }).any?
          invalid!(
            :dashboard_widget_id,
            "widgets should not set id, found #{ids.join(", ")}, use `rake kennel:import URL=` to import dashboards"
          )
        end

        # users should never set tab ids, if it happened then they did not use `import`
        if (ids = data[:tabs]&.filter_map { |t| t[:id] })&.any?
          invalid!(
            :dashboard_tab_id,
            "tabs should not set id, found #{ids.join(", ")}, use `rake kennel:import URL=` to import dashboards"
          )
        end
      end

      def render_definitions(definitions)
        definitions.map do |title, type, display_type, queries, options = {}, too_many_args = nil|
          if title.is_a?(Hash) && !type
            title # user gave a full widget, just use it
          else
            # validate inputs
            if too_many_args || (!title || !type || !queries || !options.is_a?(Hash))
              raise ArgumentError, "Expected exactly 5 arguments for each definition (title, type, display_type, queries, options)"
            end
            if (SUPPORTED_DEFINITION_OPTIONS | options.keys) != SUPPORTED_DEFINITION_OPTIONS
              raise ArgumentError, "Supported options are: #{SUPPORTED_DEFINITION_OPTIONS.map(&:inspect).join(", ")}"
            end

            # build definition
            requests = Array(queries).map do |q|
              request = { q: q }
              request[:display_type] = display_type if display_type
              request
            end
            { definition: { title: title, type: type, requests: requests, **options } }
          end
        end
      end
    end
  end
end
