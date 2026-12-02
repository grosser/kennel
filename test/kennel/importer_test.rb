# frozen_string_literal: true
require_relative "../test_helper"
require "kennel/importer"

SingleCov.covered!

describe Kennel::Importer do
  define_test_classes

  def import_requests(requests)
    response = {
      id: "abc",
      title: "hello",
      widgets: [{ definition: { widgets: [{ definition: { type: "timeseries", requests: requests } }] } }]
    }
    stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
    importer.import("dashboard", "abc")
  end

  let(:importer) { Kennel::Importer.new(Kennel::Api.new("app", "api")) }

  describe "#import" do
    it "prints simple valid code" do
      response = { id: "abc", title: "hello" }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      code = importer.import("dashboard", "abc")
      code.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "hello" },
          id: -> { "abc" },
          kennel_id: -> { "hello" }
        )
      RUBY
      code = "TestProject.new(parts: -> {[#{code}]})"
      project = eval(code, binding, __FILE__, __LINE__) # rubocop:disable Security/Eval
      project.parts.size.must_equal 1
    end

    it "refuses to import deprecated screen" do
      assert_raises ArgumentError do
        importer.import("dash", "abc")
      end
    end

    it "refuses to import deprecated dash" do
      assert_raises ArgumentError do
        importer.import("screen", "abc")
      end
    end

    it "prints complex elements" do
      response = { id: "abc", title: "a", foo: [1, 2], bar: { baz: ["123", "foo", { a: 1 }] } }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "a" },
          id: -> { "abc" },
          kennel_id: -> { "a" },
          bar: -> {
            {
              baz: [
                "123",
                "foo",
                {
                  a: 1
                }
              ]
            }
          },
          foo: -> {
            [
              1,
              2
            ]
          }
        )
      RUBY
    end

    it "prints null as nil" do
      response = { id: "abc", title: "a", bar: { baz: nil } }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "a" },
          id: -> { "abc" },
          kennel_id: -> { "a" },
          bar: -> {
            {
              baz: nil
            }
          }
        )
      RUBY
    end

    it "can import a monitor" do
      response = { id: 123, name: "hello", options: {} }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      dash = importer.import("monitor", 123)
      dash.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" }
        )
      RUBY
    end

    it "ignores empty tags" do
      response = { id: 123, name: "hello", options: {}, tags: [] }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      dash = importer.import("monitor", 123)
      dash.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" }
        )
      RUBY
    end

    # request to automate this that got ignored https://help.datadoghq.com/hc/en-us/requests/256724
    it "converts deprecated metric alert monitor type" do
      response = { id: 123, name: "hello", type: "metric alert", options: {} }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      dash = importer.import("monitor", 123)
      dash.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          type: -> { "query alert" }
        )
      RUBY
    end

    it "removes dashboard noise" do
      response = { id: "abc", title: "a", widgets: [{ definition: { type: "timeseries", legend_size: "0", foo: "bar" } }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "a" },
          id: -> { "abc" },
          kennel_id: -> { "a" },
          widgets: -> {
            [
              {
                definition: {
                  type: "timeseries",
                  foo: "bar"
                }
              }
            ]
          }
        )
      RUBY
    end

    it "removes dashboard marker label noise" do
      response = { id: "abc", title: "a", widgets: [{ definition: { markers: [{ label: " TEST " }] } }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "a" },
          id: -> { "abc" },
          kennel_id: -> { "a" },
          widgets: -> {
            [
              {
                definition: {
                  markers: [
                    {
                      label: "TEST"
                    }
                  ]
                }
              }
            ]
          }
        )
      RUBY
    end

    it "imports dashboard tab widget_ids as references" do
      response = {
        id: "abc",
        title: "a",
        widgets: [{ id: 11, definition: { type: "note" } }, { id: 22, definition: { type: "note" } }],
        tabs: [{ id: 1, name: "A", widget_ids: [22, 11] }]
      }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      importer.import("dashboard", "abc").must_include %(widget_ids: [\n          "@2",\n          "@1"\n        ])
    end

    it "fails when a dashboard tab references an unknown widget id" do
      response = {
        id: "abc",
        title: "a",
        widgets: [{ id: 11, definition: { type: "note" } }],
        tabs: [{ id: 1, name: "A", widget_ids: [99] }]
      }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      e = assert_raises(RuntimeError) { importer.import("dashboard", "abc") }
      e.message.must_equal "99 is not a valid widget id"
    end

    it "imports dashboard tabs without ids" do
      response = { id: "abc", title: "a", widgets: [], tabs: [{ id: 123, name: "A", widget_ids: [] }, { name: "B", widget_ids: [] }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "a" },
          id: -> { "abc" },
          kennel_id: -> { "a" },
          tabs: -> {
            [
              {
                name: "A",
                widget_ids: []
              },
              {
                name: "B",
                widget_ids: []
              }
            ]
          },
          widgets: -> { [] }
        )
      RUBY
    end

    it "keeps dashboard show_legend if it is not the default" do
      response = { id: "abc", title: "a", widgets: [{ definition: { type: "timeseries", legend_layout: "vertical", show_legend: true } }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "a" },
          id: -> { "abc" },
          kennel_id: -> { "a" },
          widgets: -> {
            [
              {
                definition: {
                  type: "timeseries",
                  legend_layout: "vertical",
                  show_legend: true
                }
              }
            ]
          }
        )
      RUBY
    end

    it "removes lock so we do not double it" do
      response = { id: 123, name: "hello#{Kennel::Models::Record::LOCK}", options: {} }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", 123)
      code.must_include 'name: -> { "hello" }'
    end

    it "reuses tracking id" do
      response = {
        id: 123,
        name: "hello",
        message: "Heyho\n-- Managed by kennel foo:bar in foo.rb, do not modify manually",
        options: {}
      }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", 123)
      code.must_include 'kennel_id: -> { "bar" }'
      code.must_include "<<~TEXT\n      Heyho\n      \#{super()}\n    TEXT"
    end

    it "can pick up tracking id without text" do
      response = {
        id: 123,
        name: "hello",
        message: "-- Managed by kennel foo:bar in foo.rb, do not modify manually",
        options: {}
      }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", 123)
      code.must_include 'kennel_id: -> { "bar" }'
      code.must_include "<<~TEXT\n\n      \#{super()}\n    TEXT"
    end

    it "removes monitor default" do
      response = { id: 123, name: "hello", options: { notify_audit: false, notify_no_data: true } }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", "123")
      code.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" }
        )
      RUBY
    end

    it "keeps monitor values that are not the default" do
      response = { id: 123, name: "hello", options: { notify_audit: true, notify_no_data: false } }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", "123")
      code.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          notify_audit: -> { true },
          notify_no_data: -> { false }
        )
      RUBY
    end

    it "keeps uncommon notify_no_data for log monitors" do
      response = { id: 123, type: "log alert", name: "hello", options: { notify_audit: false, notify_no_data: false } }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", "123")
      code.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          type: -> { "log alert" }
        )
      RUBY
    end

    it "flattens monitor options" do
      response = {
        id: 123,
        name: "hello",
        options: {
          notify_audit: false,
          locked: false,
          timeout_h: 0,
          include_tags: true,
          no_data_timeframe: nil,
          new_host_delay: 300,
          require_full_window: false,
          notify_no_data: false,
          renotify_interval: 120,
          thresholds: {
            critical: 25.0
          }
        }
      }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      code = importer.import("monitor", 123)
      code.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          critical: -> { 25.0 },
          notify_no_data: -> { false },
          renotify_interval: -> { 120 },
          require_full_window: -> { false }
        )
      RUBY
    end

    it "adds critical replacement" do
      response = { id: 123, name: "hello", query: "foo = 5", options: { thresholds: { critical: 5 } } }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      monitor = importer.import("monitor", 123)
      monitor.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          query: -> { "foo = \#{critical}" },
          critical: -> { 5 }
        )
      RUBY
    end

    it "adds critical replacement for different type" do
      response = { id: 123, name: "hello", query: "foo = 5", options: { critical: 5.0 } }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      monitor = importer.import("monitor", 123)
      monitor.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          query: -> { "foo = \#{critical}" },
          critical: -> { 5.0 }
        )
      RUBY
    end

    it "prints simple arrays in a single line" do
      response = { id: 123, name: "hello", tags: ["a", "b", "c"], options: {} }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      monitor = importer.import("monitor", 123)
      monitor.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          tags: -> { super() + ["a", "b", "c"] }
        )
      RUBY
    end

    it "prints message nicely" do
      response = { id: 123, name: "hello", message: "hello\n\n\nworld", options: {} }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      monitor = importer.import("monitor", 123)
      monitor.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          message: -> {
            <<~TEXT
              hello


              world
              \#{super()}
            TEXT
          }
        )
      RUBY
    end

    it "fails when requesting an unsupported resource" do
      stub_datadog_request(:get, "wut/123").to_return(body: "{}")
      e = assert_raises(ArgumentError) { importer.import("wut", 123) }
      e.message.must_equal "wut is not supported"
    end

    it "simplifies template_variables" do
      response = { id: "abc", title: "hello", template_variables: [{ default: "*", name: "pod", prefix: "pod" }, { nope: true }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "hello" },
          id: -> { "abc" },
          kennel_id: -> { "hello" },
          template_variables: -> {
            [
              "pod",
              {
                nope: true
              }
            ]
          }
        )
      RUBY
    end

    it "can import new dashboard with nl description" do
      response = { id: "abc", title: "hello", description: nil }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "hello" },
          id: -> { "abc" },
          kennel_id: -> { "hello" },
          description: -> {
            <<~TEXT

              \#{super()}
            TEXT
          }
        )
      RUBY
    end

    it "simplifies styles" do
      response = {
        id: "abc",
        title: "hello",
        widgets: [
          {
            definition: {
              requests: [{ foo: "bar", style: { line_width: "normal", palette: "dog_classic", line_type: "solid" } }]
            }
          }
        ]
      }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "hello" },
          id: -> { "abc" },
          kennel_id: -> { "hello" },
          widgets: -> {
            [
              {
                definition: {
                  requests: [
                    {
                      foo: "bar"
                    }
                  ]
                }
              }
            ]
          }
        )
      RUBY
    end

    it "can sorts important widgets fields to the top" do
      response = { id: "abc", title: "hello", widgets: [{ definition: { requests: [], title: "T", display_type: "x" } }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "hello" },
          id: -> { "abc" },
          kennel_id: -> { "hello" },
          widgets: -> {
            [
              {
                definition: {
                  title: "T",
                  display_type: "x",
                  requests: []
                }
              }
            ]
          }
        )
      RUBY
    end

    it "can sorts important nested widgets fields to the top" do
      response = { id: "abc", title: "hello", widgets: [{ definition: { widgets: [{ definition: { requests: [], title: "T", display_type: "x" } }] } }] }
      stub_datadog_request(:get, "dashboard/abc").to_return(body: response.to_json)
      dash = importer.import("dashboard", "abc")
      dash.must_equal <<~RUBY
        Kennel::Models::Dashboard.new(
          self,
          title: -> { "hello" },
          id: -> { "abc" },
          kennel_id: -> { "hello" },
          widgets: -> {
            [
              {
                definition: {
                  widgets: [
                    {
                      definition: {
                        title: "T",
                        display_type: "x",
                        requests: []
                      }
                    }
                  ]
                }
              }
            ]
          }
        )
      RUBY
    end

    it "imports event monitors critical as int because float is invalid" do
      response = { id: 123, name: "hello", query: "foo = 5", type: "event alert", options: { thresholds: { critical: 5.0 } } }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      monitor = importer.import("monitor", 123)
      monitor.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          type: -> { "event alert" },
          query: -> { "foo = \#{critical}" },
          critical: -> { 5 },
          require_full_window: -> { false }
        )
      RUBY
    end

    it "links composite monitors" do
      response = { id: 123, name: "hello", type: "composite", query: "111 && 222 && 333", options: {} }
      stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
      missing = stub_datadog_request(:get, "monitor/111").to_return(status: 404)
      not_kennel = stub_datadog_request(:get, "monitor/222").to_return(body: { message: "not in kennel" }.to_json)
      from_kennel = stub_datadog_request(:get, "monitor/333").to_return(body: { message: "-- Managed by kennel foo:bar" }.to_json)
      dash = importer.import("monitor", 123)
      dash.must_equal <<~RUBY
        Kennel::Models::Monitor.new(
          self,
          name: -> { "hello" },
          id: -> { 123 },
          kennel_id: -> { "hello" },
          type: -> { "composite" },
          query: -> { "111 && 222 && %{foo:bar}" }
        )
      RUBY
      assert_requested missing
      assert_requested not_kennel
      assert_requested from_kennel
    end

    describe "slo" do
      def call
        stub_datadog_request(:get, "slo/123").to_return(body: { data: response }.to_json)
        importer.import("slo", 123)
      end

      let(:response) do
        { id: 123, name: "hello", tags: ["foo"], thresholds: [{ timeframe: "7d" }, { timeframe: "30d" }], timeframe: "7d" }
      end

      it "can import" do
        call.must_equal <<~RUBY
          Kennel::Models::Slo.new(
            self,
            name: -> { "hello" },
            id: -> { 123 },
            kennel_id: -> { "hello" },
            tags: -> { super() + ["foo"] },
            thresholds: -> {
              [
                {
                  timeframe: "7d"
                },
                {
                  timeframe: "30d"
                }
              ]
            }
          )
        RUBY
      end

      it "sets primary if needed" do
        response[:timeframe] = "30d"
        call.must_equal <<~RUBY
          Kennel::Models::Slo.new(
            self,
            name: -> { "hello" },
            id: -> { 123 },
            kennel_id: -> { "hello" },
            tags: -> { super() + ["foo"] },
            primary: -> { "30d" },
            thresholds: -> {
              [
                {
                  timeframe: "7d"
                },
                {
                  timeframe: "30d"
                }
              ]
            }
          )
        RUBY
      end

      it "does not crash without thresholds" do
        response.delete(:thresholds)
        call
      end

      it "keeps only sli_specification when slo is migrated to bad events and would ignore query" do
        response[:query] = { numerator: "a", denominator: "b" }
        response[:sli_specification] = { count: { bad_events_formula: "x", total_events_formula: "y" } }
        result = call
        result.must_include "sli_specification:"
        result.wont_include "query:"
      end

      it "keeps only query when slo is not migrated to bad events and would ignore sli_specification" do
        response[:query] = { numerator: "a", denominator: "b" }
        response[:sli_specification] = { count: { total_events_formula: "y" } }
        result = call
        result.must_include "query:"
        result.wont_include "sli_specification:"
      end

      it "keeps existing when there is just 1" do
        response[:query] = { numerator: "a", denominator: "b" }
        result = call
        result.must_include "query:"
        result.wont_include "sli_specification:"
      end
    end

    describe "synthetic test" do
      it "import basic" do
        response = { public_id: 123, name: "hello", tags: ["foo"], locations: ["abc"] }
        stub_datadog_request(:get, "synthetics/tests/123").to_return(body: response.to_json)
        test = importer.import("synthetics/tests", 123)
        test.must_equal <<~RUBY
          Kennel::Models::SyntheticTest.new(
            self,
            name: -> { "hello" },
            id: -> { 123 },
            kennel_id: -> { "hello" },
            tags: -> { super() + ["foo"] },
            locations: -> { ["abc"] }
          )
        RUBY
      end

      it "imports all locations as all" do
        response = { public_id: 123, name: "hello", tags: ["foo"], locations: Kennel::Models::SyntheticTest::LOCATIONS }
        stub_datadog_request(:get, "synthetics/tests/123").to_return(body: response.to_json)
        test = importer.import("synthetics/tests", 123)
        test.must_include "locations: -> { :all }"
      end

      # "synthetics alert" monitors are not in the monitor index
      it "blocks bad import of monitors that could never be synced" do
        response = { id: 123, name: "hello", type: "synthetics alert", options: {} }
        stub_datadog_request(:get, "monitor/123").to_return(body: response.to_json)
        e = assert_raises { importer.import("monitor", 123) }
        e.message.must_include "synthetic test"
      end
    end

    describe "converting verbose api format to simple" do
      # regular assert_includes prints inspected strings which makes visual diffing hard
      def assert_include_with_print(expected, actual)
        if expected.include?(actual)
          assert true # count 1 assertion
        else
          flunk "Expected:\n#{expected}\nTo include:\n#{actual}"
        end
      end

      it "converts simple" do
        assert_include_with_print(
          import_requests([{
            response_format: "timeseries",
            queries: [{ query: "a:b", data_source: "metrics" }]
          }]).gsub(/^              /, ""),
          <<~CODE
            definition: {
              type: "timeseries",
              requests: [
                {
                  q: "a:b"
                }
              ]
            }
          CODE
        )
      end

      it "leaves functions alone" do
        assert_include_with_print(
          import_requests([{
            response_format: "timeseries",
            formulas: [{ formula: "default_zero(query1)" }],
            queries: [{ query: "a:b", data_source: "metrics" }]
          }]).gsub(/^              /, ""),
          "queries"
        )
      end

      it "leaves mismatching type alone" do
        assert_include_with_print(
          import_requests([{
            response_format: "foobar",
            formulas: [{ formula: "query1" }],
            queries: [{ query: "a:b", data_source: "metrics" }]
          }]).gsub(/^              /, ""),
          "queries"
        )
      end

      [0, 1].each do |q|
        it "converts simple with formula query#{q}" do
          assert_include_with_print(
            import_requests([{
              response_format: "timeseries",
              formulas: [{ formula: "query#{q}" }],
              queries: [{ query: "a:b", data_source: "metrics" }]
            }]).gsub(/^              /, ""),
            <<~CODE
              definition: {
                type: "timeseries",
                requests: [
                  {
                    q: "a:b"
                  }
                ]
              }
            CODE
          )
        end
      end

      it "keeps multiple" do
        assert_include_with_print(
          import_requests([{
            response_format: "timeseries",
            formulas: [{ formula: "query1" }, { formula: "query2" }],
            queries: [
              { query: "a:b", data_source: "metrics", name: "query1" },
              { query: "a:c", data_source: "metrics", name: "query2" }
            ]
          }]),
          "queries"
        )
      end

      it "keeps unknown" do
        assert_include_with_print(
          import_requests([{
            response_format: "timeseries",
            queries: [
              { query: "a:b", data_source: "wut", name: "query1" }
            ]
          }]),
          "queries"
        )
      end

      it "keeps alias" do
        assert_include_with_print(
          import_requests([{
            response_format: "timeseries",
            formulas: [{ formula: "query1", alias: "test" }],
            queries: [
              { query: "a:b", data_source: "wut", name: "query1" }
            ]
          }]),
          "queries"
        )
      end
    end

    describe "converting to q: :metadata" do
      it "converts" do
        import_requests([{
          q: "a,b",
          metadata: [
            { alias_name: "foo", expression: "a" },
            { alias_name: "bar", expression: "b" }
          ]
        }]).must_include " q: :metadata,\n"
      end

      it "ignores bad requests without query" do
        import_requests([{ metadata: [] }])
      end

      it "ignores requests hash" do
        import_requests(a: 1)
      end

      it "ignores bad requests without expression" do
        import_requests [{ q: "x", metadata: [{}] }]
      end
    end
  end

  describe "#pretty_print" do
    it "prints simple" do
      importer.send(:pretty_print, foo: { bar: "baz" }).must_equal "  foo: -> {\n    {\n      bar: \"baz\"\n    }\n  }"
    end

    it "prints numbers" do
      importer.send(:pretty_print, foo: { "1" => 2 }).must_equal "  foo: -> {\n    {\n      \"1\": 2\n    }\n  }"
    end

    it "prints nils" do
      importer.send(:pretty_print, foo: { bar: nil }).must_equal "  foo: -> {\n    {\n      bar: nil\n    }\n  }"
    end

    it "prints non-symbolizable" do
      importer.send(:pretty_print, foo: { "a-b" => 1 }).must_equal "  foo: -> {\n    {\n      \"a-b\": 1\n    }\n  }"
    end

    it "prints empty arrays as single line" do
      importer.send(:pretty_print, foo: { bar: [] }).must_equal "  foo: -> {\n    {\n      bar: []\n    }\n  }"
    end

    it "prints empty hash as single line because that is what rubocop wants for Layout/SpaceInsideHashLiteralBraces" do
      importer.send(:pretty_print, foo: { bar: {} }).must_equal "  foo: -> {\n    {\n      bar: {}\n    }\n  }"
    end
  end

  describe "#convert_strings_to_heredoc" do
    def call(string)
      importer.send(:convert_strings_to_heredoc, string)
    end

    it "leaves normal things alone" do
      call("foo").must_equal "foo"
    end

    it "converts long strings" do
      call(%(  a: "b\\nc"\nstuff)).must_equal %(  a: <<~TXT\n    b\n    c\n  TXT\nstuff)
    end

    it "leaves commands" do
      call(%(  a: "b\\nc",\nstuff)).must_equal %(  a: <<~TXT,\n    b\n    c\n  TXT\nstuff)
    end

    it "removes trailing newlines" do
      call(%(  a: "b\\nc\\n",\nstuff)).must_equal %(  a: <<~TXT,\n    b\n    c\n  TXT\nstuff)
    end

    it "does not eat newlines" do
      call(%(  foo: "a\\nb",\n"stuff")).must_equal %(  foo: <<~TXT,\n    a\n    b\n  TXT\n"stuff")
    end

    it "does not convert just spaces" do
      call(%(  "stuff"\n)).must_equal %(  "stuff"\n)
    end

    it "removes trailing spaces" do
      call(%(  a: "b\\n\\nc  \\nd"\nstuff)).must_equal %(  a: <<~TXT\n    b\n\n    c\n    d\n  TXT\nstuff)
    end
  end
end
