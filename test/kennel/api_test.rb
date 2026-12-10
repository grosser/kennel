# frozen_string_literal: true
require_relative "../test_helper"

SingleCov.covered!

describe Kennel::Api do
  let(:api) { Kennel::Api.new("app", "api") }

  def tracking(id)
    "Whatever\n-- Managed by kennel #{id} in some/file.rb"
  end

  describe ".new" do
    it "can use specified keys" do
      with_env("DATADOG_APP_KEY" => nil, "DATADOG_API_KEY" => nil) do
        api = Kennel::Api.new("foo", "bar")
        api.instance_variable_get(:@app_key).must_equal "foo"
        api.instance_variable_get(:@api_key).must_equal "bar"
      end
    end

    it "uses the specified keys instead of the default" do
      with_env("DATADOG_APP_KEY" => "k1", "DATADOG_API_KEY" => "k2") do
        api = Kennel::Api.new("foo", "bar")
        api.instance_variable_get(:@app_key).must_equal "foo"
        api.instance_variable_get(:@api_key).must_equal "bar"
      end
    end

    it "can use the default keys" do
      with_env("DATADOG_APP_KEY" => "k1", "DATADOG_API_KEY" => "k2") do
        api = Kennel::Api.new
        api.instance_variable_get(:@app_key).must_equal "k1"
        api.instance_variable_get(:@api_key).must_equal "k2"
      end
    end

    it "fails if the default keys are missing" do
      with_env("DATADOG_APP_KEY" => nil, "DATADOG_API_KEY" => nil) do
        assert_raises(KeyError) { Kennel::Api.new }
      end
    end
  end

  describe "#show" do
    it "fetches monitor" do
      stub_datadog_request(:get, "monitor/1234")
        .with(body: nil, headers: { "Content-Type" => "application/json" })
        .to_return(body: { bar: "foo" }.to_json)
      answer = api.show("monitor", 1234)
      answer.must_equal(bar: "foo", klass: Kennel::Models::Monitor, tracking_id: nil)
    end

    it "fetches slo" do
      stub_datadog_request(:get, "slo/1234").to_return(body: { data: { bar: "foo" } }.to_json)
      answer = api.show("slo", "1234")
      answer.must_equal(bar: "foo", klass: Kennel::Models::Slo, tracking_id: nil)
    end

    it "fetches synthetics test" do
      stub_datadog_request(:get, "synthetics/tests/1234").to_return(body: { public_id: "1234" }.to_json)
      answer = api.show("synthetics/tests", "1234")
      answer.must_equal(id: "1234", klass: Kennel::Models::SyntheticTest, tracking_id: nil)
    end

    it "can pass params so external users can filter" do
      stub_datadog_request(:get, "monitor/1234", "&foo=bar")
        .with(body: nil, headers: { "Content-Type" => "application/json" })
        .to_return(body: { bar: "foo" }.to_json)
      api.show("monitor", 1234, { foo: "bar" }).must_equal(bar: "foo", klass: Kennel::Models::Monitor, tracking_id: nil)
    end

    it "does not ignore 404" do
      stub_datadog_request(:get, "monitor/1234").to_return(status: 404)
      assert_raises RuntimeError do
        api.show("monitor", 1234).must_equal({})
      end.message.must_include "Error 404 during GET"
    end
  end

  describe "#list" do
    it "fetches monitors" do
      stub_datadog_request(:get, "monitor", "&foo=bar")
        .with(body: nil, headers: { "Content-Type" => "application/json" })
        .to_return(body: [{ message: "no tracking" }, { message: tracking("xxx:yyy") }].to_json)
      answer = api.list("monitor", foo: "bar")
      answer.must_equal(
        [
          { message: "no tracking", klass: Kennel::Models::Monitor, tracking_id: nil },
          { message: tracking("xxx:yyy"), klass: Kennel::Models::Monitor, tracking_id: "xxx:yyy" }
        ]
      )
    end

    it "fetches dashboards" do
      stub_datadog_request(:get, "dashboard")
        .to_return(body: { dashboards: [{ bar: "foo" }] }.to_json)
      answer = api.list("dashboard")
      answer.must_equal [{ bar: "foo", klass: Kennel::Models::Dashboard, tracking_id: nil }]
    end

    it "shows a descriptive failure when request fails" do
      stub_datadog_request(:get, "monitor", "&foo=bar")
        .to_return(status: 300, body: "foo")
      e = assert_raises(RuntimeError) { api.list("monitor", foo: "bar") }
      e.message.must_equal "Error 300 during GET /api/v1/monitor?foo=bar\nfoo"
    end

    it "fetches syntetic tests" do
      stub_datadog_request(:get, "synthetics/tests").to_return(body: { tests: [{ public_id: "123" }] }.to_json)
      answer = api.list("synthetics/tests")
      answer.must_equal [{ id: "123", klass: Kennel::Models::SyntheticTest, tracking_id: nil }]
    end

    it "fetches unknown types" do
      stub_datadog_request(:get, "monitor/123/search_events").to_return(body: [{ id: "12345" }].to_json)
      answer = api.list("monitor/123/search_events")
      answer.must_equal [{ id: "12345" }]
    end

    describe "slo" do
      it "paginates" do
        stub_datadog_request(:get, "slo", "&limit=1000&offset=0").to_return(body: { data: Array.new(1000) { { bar: "foo" } } }.to_json)
        stub_datadog_request(:get, "slo", "&limit=1000&offset=1000").to_return(body: { data: [{ bar: "foo"  }] }.to_json)
        answer = api.list("slo")
        answer.size.must_equal 1001
        answer.map { |r| r.fetch(:klass) }.must_equal([Kennel::Models::Slo] * 1001)
      end

      it "fails when pagination would not work" do
        assert_raises(ArgumentError) { api.list("slo", limit: 100) }
        assert_raises(ArgumentError) { api.list("slo", offset: 100) }
      end
    end
  end

  describe "#create" do
    it "creates a monitor" do
      stub_datadog_request(:post, "monitor")
        .with(body: "{\"foo\":\"bar\"}").to_return(body: { bar: "foo" }.to_json)
      answer = api.create("monitor", foo: "bar")
      answer.must_equal(bar: "foo", klass: Kennel::Models::Monitor, tracking_id: nil)
    end

    it "shows a descriptive failure when request fails" do
      stub_datadog_request(:post, "monitor")
        .with(body: "{\"foo\":\"bar\"}").to_return(body: { bar: "foo" }.to_json, status: 300)
      e = assert_raises(RuntimeError) { api.create("monitor", foo: "bar") }
      e.message.must_equal <<~TEXT.strip
        Error 300 during POST /api/v1/monitor
        request:
        {
          "foo": "bar"
        }
        response:
        {"bar":"foo"}
      TEXT
    end

    it "does not crash when datadog returns ascii encoding" do
      stub_datadog_request(:post, "monitor")
        .to_return(body: "hi \255".dup.force_encoding(Encoding::ASCII), status: 300)
      e = assert_raises(RuntimeError) { api.create("monitor", foo: "bar #{Kennel::Models::Record::LOCK}") }
      e.message.must_include "hi �"
    end

    it "unwraps slo array reply" do
      stub_datadog_request(:post, "slo").to_return(body: { data: [{ bar: "foo" }] }.to_json)
      api.create("slo", foo: "bar").must_equal(bar: "foo", klass: Kennel::Models::Slo, tracking_id: nil)
    end

    it "fixes synthetic test public_id" do
      stub_datadog_request(:post, "synthetics/tests").to_return(body: { public_id: "123" }.to_json)
      api.create("synthetics/tests", foo: "bar").must_equal(id: "123", klass: Kennel::Models::SyntheticTest, tracking_id: nil)
    end
  end

  describe "#update" do
    it "updates a monitor" do
      stub_datadog_request(:put, "monitor/123")
        .with(body: "{\"foo\":\"bar\"}").to_return(body: { bar: "foo" }.to_json)
      answer = api.update("monitor", 123, foo: "bar")
      answer.must_equal(bar: "foo", klass: Kennel::Models::Monitor, tracking_id: nil)
    end

    it "updates a synthetics test" do
      stub_datadog_request(:put, "synthetics/tests/123").to_return(body: { public_id: "123" }.to_json)
      api.update("synthetics/tests", "123", foo: "bar").must_equal(id: "123", klass: Kennel::Models::SyntheticTest, tracking_id: nil)
    end

    describe "dashboard widget ids" do
      it "restores widget ids by title" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { title: "Bar" } }] }.to_json
        )
        expected = { widgets: [{ definition: { title: "Bar" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { title: "Bar" }, id: 111 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "restores widget ids by url when they have no title" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { type: "image", url: "a", modified: "changed-by-ui" } }] }.to_json
        )
        expected = { widgets: [{ definition: { type: "image", url: "a", modified: "changed-again" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { type: "image", url: "a", modified: "changed-again" }, id: 111 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "restores widget ids by content when they have no title or url" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { type: "note", content: "hello" } }] }.to_json
        )
        expected = { widgets: [{ definition: { type: "note", content: "hello", modified: "changed-by-ui" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { type: "note", content: "hello", modified: "changed-by-ui" }, id: 111 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "restores widget ids by position as a last resort" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { type: "foo" } }, { id: 222, definition: { type: "bar" } }] }.to_json
        )
        expected = { widgets: [{ definition: { type: "foo" } }, { definition: { type: "bar" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { type: "foo" }, id: 111 }, { definition: { type: "bar" }, id: 222 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "restores widget ids when untitled widgets were reordered in the UI" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: {
            widgets: [
              { id: 222, definition: { type: "image", url: "b" } },
              { id: 111, definition: { type: "image", url: "a" } }
            ],
            tabs: [{ id: 1, name: "A", widget_ids: [111, 222] }]
          }.to_json
        )
        expected = {
          widgets: [
            { definition: { type: "image", url: "a" } },
            { definition: { type: "image", url: "b" } }
          ],
          tabs: [{ name: "A", widget_ids: [111, 222] }]
        }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: {
            widgets: [
              { definition: { type: "image", url: "a" }, id: 111 },
              { definition: { type: "image", url: "b" }, id: 222 }
            ],
            tabs: [{ name: "A", widget_ids: [111, 222], id: 1 }]
          }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "restores nested widget ids using the group title" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: {
            widgets: [{ id: 1, definition: { type: "group", title: "Foo", widgets: [{ id: 222, definition: { title: "Bar" } }] } }]
          }.to_json
        )
        expected = { widgets: [{ definition: { type: "group", title: "Foo", widgets: [{ definition: { title: "Bar" } }] } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(
            body: {
              widgets: [{ definition: { type: "group", title: "Foo", widgets: [{ definition: { title: "Bar" }, id: 222 }] }, id: 1 }]
            }.to_json
          )
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "restores ids for widgets with the same title without duplicating them" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { title: "Bar" } }, { id: 222, definition: { title: "Bar" } }] }.to_json
        )
        expected = { widgets: [{ definition: { title: "Bar" } }, { definition: { title: "Bar" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { title: "Bar" }, id: 111 }, { definition: { title: "Bar" }, id: 222 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "reuses leftover widget ids for renamed widgets" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { title: "Old" } }, { id: 222, definition: { title: "Bar" } }] }.to_json
        )
        expected = { widgets: [{ definition: { title: "Bar" } }, { definition: { title: "New" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { title: "Bar" }, id: 222 }, { definition: { title: "New" }, id: 111 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "does not set ids when there are more new widgets than old ids" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [{ id: 111, definition: { title: "Bar" } }] }.to_json
        )
        expected = { widgets: [{ definition: { title: "Bar" } }, { definition: { title: "New" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { title: "Bar" }, id: 111 }, { definition: { title: "New" } }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "does not hand out top-level ids to nested widgets or nested ids to top-level widgets" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: {
            widgets: [
              { id: 111, definition: { title: "Old widget" } },
              { id: 1, definition: { type: "group", title: "Old", widgets: [{ id: 222, definition: { title: "Nested" } }] } }
            ]
          }.to_json
        )
        expected = {
          widgets: [
            { definition: { type: "group", title: "New", widgets: [{ definition: { title: "New nested" } }] } },
            { definition: { title: "New widget" } }
          ]
        }
        stub_datadog_request(:put, "dashboard/123")
          .with(
            body: {
              widgets: [
                { definition: { type: "group", title: "New", widgets: [{ definition: { title: "New nested" }, id: 222 }] }, id: 111 },
                { definition: { title: "New widget" }, id: 1 }
              ]
            }.to_json
          )
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "does nothing when there are no widgets" do
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { title: "Foo" }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, title: "Foo")
      end

      it "does nothing when the current dashboard is gone" do
        stub_datadog_request(:get, "dashboard/123").to_return(status: 404)
        expected = { widgets: [{ definition: { title: "Bar" } }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [{ definition: { title: "Bar" } }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end
    end

    describe "dashboard tab ids" do
      it "restores tab ids by name" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [], tabs: [{ id: 1, name: "A" }, { id: 2, name: "B" }] }.to_json
        )
        expected = { widgets: [], tabs: [{ name: "B" }, { name: "A" }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [], tabs: [{ name: "B", id: 2 }, { name: "A", id: 1 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "reuses old tab ids for renamed tabs" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [], tabs: [{ id: 1, name: "A" }] }.to_json
        )
        expected = { widgets: [], tabs: [{ name: "B" }] }
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [], tabs: [{ name: "B", id: 1 }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end

      it "generates tab ids when the current dashboard has no tabs" do
        stub_datadog_request(:get, "dashboard/123").to_return(
          body: { widgets: [] }.to_json
        )
        expected = { widgets: [], tabs: [{ name: "A" }] }
        SecureRandom.expects(:uuid).returns("uuid-1")
        stub_datadog_request(:put, "dashboard/123")
          .with(body: { widgets: [], tabs: [{ name: "A", id: "uuid-1" }] }.to_json)
          .to_return(body: "{}")
        api.update("dashboard", 123, expected)
      end
    end
  end

  describe "#delete" do
    it "deletes a monitor" do
      stub_datadog_request(:delete, "monitor/123", "&force=true").to_return(body: "{}")
      api.delete("monitor", 123).must_equal({})
    end

    it "deletes a dash" do
      stub_datadog_request(:delete, "dash/123", "&force=true")
        .with(body: nil).to_return(body: "")
      api.delete("dash", 123).must_equal({})
    end

    it "deletes synthetic" do
      stub_datadog_request(:post, "synthetics/tests/delete")
        .with(body: { public_ids: [123] }.to_json)
        .to_return(body: "")
      api.delete("synthetics/tests", 123).must_equal({})
    end

    it "shows a descriptive failure when request fails, without including api keys" do
      stub_datadog_request(:delete, "monitor/123", "&force=true")
        .with(body: nil).to_return(body: "{}", status: 300)
      e = assert_raises(RuntimeError) { api.delete("monitor", 123) }
      e.message.must_equal <<~TEXT.strip
        Error 300 during DELETE /api/v1/monitor/123?force=true
        {}
      TEXT
    end

    it "ignores 404" do
      stub_datadog_request(:delete, "monitor/123", "&force=true").to_return(status: 404)
      api.delete("monitor", 123).must_be_nil
    end
  end

  describe "#fill_details!" do
    in_temp_dir # uses file-cache

    it "does nothing when not needed" do
      api.fill_details!("monitor", {})
    end

    it "fills dashboards" do
      stub_datadog_request(:get, "dashboard/123").to_return(body: { bar: "foo" }.to_json)
      list = [{ id: "123", modified_at: "123" }]
      api.fill_details!("dashboard", list)
      list.must_equal [{ id: "123", klass: Kennel::Models::Dashboard, tracking_id: nil, modified_at: "123", bar: "foo" }]
    end

    it "caches" do
      show = stub_datadog_request(:get, "dashboard/123").to_return(body: "{}")
      2.times do
        api.fill_details!("dashboard", [{ id: "123", modified_at: "123" }])
      end
      assert_requested show, times: 1
    end

    it "does not cache when modified" do
      show = stub_datadog_request(:get, "dashboard/123").to_return(body: "{}")
      2.times do |i|
        api.fill_details!("dashboard", [{ id: "123", modified_at: i }])
      end
      assert_requested show, times: 2
    end

    it "returns the number of uncached fetches" do
      stub_datadog_request(:get, "dashboard/123").to_return(body: "{}")
      stub_datadog_request(:get, "dashboard/456").to_return(body: "{}")
      list = [{ id: "123", modified_at: "1" }, { id: "456", modified_at: "1" }]
      api.fill_details!("dashboard", list).must_equal 2
    end

    it "returns 0 when all results come from the cache" do
      stub_datadog_request(:get, "dashboard/123").to_return(body: "{}")
      api.fill_details!("dashboard", [{ id: "123", modified_at: "1" }])
      api.fill_details!("dashboard", [{ id: "123", modified_at: "1" }]).must_equal 0
    end

    it "drops dashboards that were deleted between list and show" do
      stub_datadog_request(:get, "dashboard/123").to_return(body: { bar: "foo" }.to_json)
      stub_datadog_request(:get, "dashboard/456").to_return(status: 404)
      list = [{ id: "123", modified_at: "1" }, { id: "456", modified_at: "1" }]
      api.fill_details!("dashboard", list).must_equal 2
      list.must_equal [{ id: "123", klass: Kennel::Models::Dashboard, tracking_id: nil, modified_at: "1", bar: "foo" }]
    end
  end

  describe "rate limiting" do
    capture_std

    it "retries on a rate-limited response" do
      request = stub_datadog_request(:get, "monitor/1234").to_return(
        [
          { status: 429, headers: {
            "X-RateLimit-Name": "too many secrets",
            "X-RateLimit-Limit": "1000",
            "X-RateLimit-Period": "60",
            "X-RateLimit-Remaining": "-5",
            "X-RateLimit-Reset": "0.01"
          } },
          { status: 200, body: { foo: "bar" }.to_json }
        ]
      )
      api.show("monitor", 1234).must_equal(foo: "bar", klass: Kennel::Models::Monitor, tracking_id: nil)
      assert_requested request, times: 2
      stderr.string.must_equal "Datadog rate limit \"too many secrets\" hit (1000 requests per 60 seconds); sleeping 0.01 seconds before trying again\n"
    end
  end

  describe "retries" do
    capture_std

    it "does not retry success" do
      request = stub_datadog_request(:get, "monitor/1234").to_return(body: { bar: "foo" }.to_json)
      api.show("monitor", 1234).must_equal(bar: "foo", klass: Kennel::Models::Monitor, tracking_id: nil)
      assert_requested request
    end

    it "does not retry user caused failures" do
      request = stub_datadog_request(:get, "monitor/1234").to_return(body: { bar: "foo" }.to_json, status: 400)
      assert_raises(RuntimeError) { api.show("monitor", 1234) }
      assert_requested request
    end

    it "does not retry un-retryable request types" do
      request = stub_datadog_request(:delete, "monitor/1234", "&force=true")
        .to_return(body: { bar: "foo" }.to_json, status: 400)
      assert_raises(RuntimeError) { api.delete("monitor", 1234) }
      assert_requested request
    end

    it "uses exponential backoff with jitter" do
      api.send(:retry_backoff_time, 0).must_be_within_delta 0.075, 0.025
      api.send(:retry_backoff_time, 0).wont_equal api.send(:retry_backoff_time, 0)
      api.send(:retry_backoff_time, 4).must_be_within_delta 1.2, 0.4
    end

    it "retries on update" do
      request = stub_datadog_request(:put, "monitor/1234").to_return(
        [
          { status: 500 },
          { status: 200, body: { foo: "bar" }.to_json }
        ]
      )
      api.stubs(:sleep)
      api.update("monitor", 1234, {})
      assert_requested request, times: 2
      stderr.string.must_equal "Retrying on server error 500 for /api/v1/monitor/1234\n"
    end

    it "retries on random 500 errors" do
      request = stub_datadog_request(:get, "monitor/1234").to_return(
        [
          { status: 500 },
          { status: 200, body: { foo: "bar" }.to_json }
        ]
      )
      api.stubs(:sleep)
      api.show("monitor", 1234).must_equal(foo: "bar", klass: Kennel::Models::Monitor, tracking_id: nil)
      assert_requested request, times: 2
      stderr.string.must_equal "Retrying on server error 500 for /api/v1/monitor/1234\n"
    end

    it "retries on timeout" do
      request = stub_datadog_request(:get, "monitor/1234").to_timeout
      assert_raises Faraday::ConnectionFailed do
        api.show("monitor", 1234).must_equal foo: "bar"
      end
      assert_requested request, times: 3
      stderr.string.scan(/\d retries left/).must_equal ["1 retries left", "0 retries left"]
    end

    it "fails when no request would be made" do
      e = assert_raises(ArgumentError) { api.send(:request_with_retries, "/x", 0) {} }
      e.message.must_equal "tries must be > 0"
    end

    it "fails on repeated errors" do
      request = stub_datadog_request(:get, "monitor/1234").to_return(status: 500)
      api.stubs(:sleep)
      e = assert_raises(RuntimeError) { api.show("monitor", 1234) }
      e.message.must_equal "Error 500 during GET /api/v1/monitor/1234\n"
      assert_requested request, times: 5
      stderr.string.must_equal "Retrying on server error 500 for /api/v1/monitor/1234\n" * 4
    end
  end

  describe "force get cache" do
    in_temp_dir # uses file-cache
    with_env FORCE_GET_CACHE: "true"

    it "caches" do
      get = stub_datadog_request(:get, "monitor/1234").to_return(body: "{}")
      2.times { api.show("monitor", 1234).must_equal(klass: Kennel::Models::Monitor, tracking_id: nil) }
      assert_requested get, times: 1
    end
  end
end
