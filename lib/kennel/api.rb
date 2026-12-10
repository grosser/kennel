# frozen_string_literal: true
# encapsulates knowledge around how the api works
# especially 1-off weirdness that should not leak into other parts of the code
module Kennel
  class Api
    CACHE_FILE = ENV.fetch("KENNEL_API_CACHE_FILE", "tmp/cache/details")

    def self.with_tracking(api_resource, reply)
      klass = Models::Record.api_resource_map[api_resource]
      return reply unless klass # do not blow up on unknown models

      reply.merge(
        klass: klass,
        tracking_id: klass.parse_tracking_id(reply)
      )
    end

    def initialize(app_key = nil, api_key = nil)
      @app_key = app_key || ENV.fetch("DATADOG_APP_KEY")
      @api_key = api_key || ENV.fetch("DATADOG_API_KEY")
      url = Utils.path_to_url("")
      @client = Faraday.new(url: url)
    end

    def show(api_resource, id, params = {}, ignore_404: false)
      response = request :get, "/api/v1/#{api_resource}/#{id}", params: params, ignore_404: ignore_404
      return if response.nil? # 404 that was ignored
      response = response.fetch(:data) if api_resource == "slo"
      response[:id] = response.delete(:public_id) if api_resource == "synthetics/tests"
      self.class.with_tracking(api_resource, response)
    end

    def list(api_resource, params = {})
      with_pagination api_resource == "slo", params do |paginated_params|
        response = request :get, "/api/v1/#{api_resource}", params: paginated_params
        response = response.fetch(:dashboards) if api_resource == "dashboard"
        response = response.fetch(:data) if api_resource == "slo"
        if api_resource == "synthetics/tests"
          response = response.fetch(:tests)
          response.each { |r| r[:id] = r.delete(:public_id) }
        end

        # ignore monitor synthetics create and that inherit the kennel_id, we do not directly manage them
        response.reject! { |m| m[:type] == "synthetics alert" } if api_resource == "monitor"

        response.map { |r| self.class.with_tracking(api_resource, r) }
      end
    end

    def create(api_resource, attributes)
      response = request :post, "/api/v1/#{api_resource}", body: attributes
      response = response.fetch(:data).first if api_resource == "slo"
      response[:id] = response.delete(:public_id) if api_resource == "synthetics/tests"
      self.class.with_tracking(api_resource, response)
    end

    def update(api_resource, id, attributes)
      restore_widget_ids(id, attributes) if api_resource == "dashboard"

      response = request :put, "/api/v1/#{api_resource}/#{id}", body: attributes
      response[:id] = response.delete(:public_id) if api_resource == "synthetics/tests"
      self.class.with_tracking(api_resource, response)
    end

    # - force=true to not dead-lock on dependent monitors+slos
    #   external dependency on kennel managed resources is their problem, we don't block on it
    #   (?force=true did not work, force for dashboard is not documented but does not blow up)
    def delete(api_resource, id)
      if api_resource == "synthetics/tests"
        # https://docs.datadoghq.com/api/latest/synthetics/#delete-tests
        request :post, "/api/v1/#{api_resource}/delete", body: { public_ids: [id] }, ignore_404: true
      else
        request :delete, "/api/v1/#{api_resource}/#{id}", params: { force: "true" }, ignore_404: true
      end
    end

    # fill the resource with the full response from the `show` if `list` does not return it
    def fill_details!(api_resource, list)
      details_cache do |cache|
        results = Utils.parallel(list) { |a| fill_detail!(api_resource, a, cache) }

        # drop resources that were not found (race condition between listing and showing)
        list.select!.with_index { |_, i| results[i][1] }

        results.count { |uncached, _| uncached }
      end
    end

    private

    # keep widget + tab ids stable so stored dashboard urls that point at a widget or tab do not break on every update
    # ids are dropped when diffing since storing them would be ugly, so restore the previous ids by matching widget titles
    # top-level and nested widgets use separate id pools since tabs reference top-level widgets (groups or not)
    # and should not end up pointing at a nested widget
    def restore_widget_ids(id, attributes)
      return unless (widgets = attributes[:widgets])
      return unless (current = show("dashboard", id, {}, ignore_404: true))

      old_top, old_nested = partition_top_level(current[:widgets])
      new_top, new_nested = partition_top_level(widgets)
      reuse_ids(old_top, new_top)
      reuse_ids(old_nested, new_nested)

      return unless (tabs = attributes[:tabs])

      old_tabs = (current[:tabs] || []).map { |t| [t[:name], t] }
      new_tabs = tabs.map { |t| [t[:name], t] }
      reuse_ids(old_tabs, new_tabs)

      # new tabs get a fake id since the api requires one
      tabs.each { |tab| tab[:id] ||= SecureRandom.uuid }
    end

    # split all widgets including nested ones into [key, widget] pairs of top-level and nested widgets
    # nested keys have a group title prefix, so they have 2 elements
    def partition_top_level(widgets)
      pairs = []
      each_widget_with_title(widgets) { |key, widget| pairs << [key, widget] }
      pairs.partition { |key, _| key.size == 1 }
    end

    # assign old ids to new items: exact key matches first, then leftover ids in order to reuse as many ids as possible
    # not setting nils so we get the proper `{"errors":["Required parameter 'id' is missing"]}` error
    def reuse_ids(old_pairs, new_pairs)
      # [[key, item{id}]] -> {key -> [id]}
      pool = old_pairs.group_by(&:first).transform_values { |pairs| pairs.map { |_, item| item[:id] } }

      unmatched = new_pairs.filter_map do |key, item|
        next item unless (id = pool[key]&.shift)
        item[:id] = id
        nil
      end

      leftover = pool.values.flatten
      unmatched.each do |item|
        break unless (id = leftover.shift)
        item[:id] = id
      end
    end

    # yield each widget with a key built from its group optional title and its own title
    # untitled widgets (e.g. images) are keyed by their url or content, their other attributes are
    # randomly changed by the UI and positions change when widgets are reordered
    # widgets with no stable key are matched by position as a last resort
    def each_widget_with_title(widgets, prefix: nil, &block)
      widgets.each_with_index do |widget, index|
        title = widget.dig(:definition, :title)
        title = widget.dig(:definition, :url) || widget.dig(:definition, :content) || index if title.to_s.empty?
        key = prefix ? [prefix, title] : [title]
        yield key, widget
        if (nested = widget.dig(:definition, :widgets))
          each_widget_with_title(nested, prefix: title, &block)
        end
      end
    end

    def with_pagination(enabled, params)
      return yield params unless enabled
      raise ArgumentError if params[:limit] || params[:offset]
      limit = 1000
      offset = 0
      all = []

      loop do
        response = yield params.merge(limit: limit, offset: offset)
        all.concat response
        return all if response.size < limit
        offset += limit
      end
    end

    # Make diff work even though we cannot mass-fetch definitions
    # @return [uncached, found]
    def fill_detail!(api_resource, a, cache)
      uncached = false
      args = [api_resource, a.fetch(:id)]
      full = cache.fetch(args, a.fetch(:modified_at)) do
        uncached = true
        show(*args, ignore_404: true)
      end
      a.merge!(full) if full
      [uncached, !!full]
    end

    def details_cache(&block)
      cache = FileCache.new CACHE_FILE, Kennel::VERSION
      cache.open(&block)
    end

    def request(method, path, body: nil, params: {}, ignore_404: false, tries: 5)
      path = "#{path}?#{Faraday::FlatParamsEncoder.encode(params)}" if params.any?
      cached = (ENV["FORCE_GET_CACHE"] && method == :get)

      with_cache cached, path do
        response = request_with_retries(path, tries) do
          @client.send(method, path) do |request|
            request.body = JSON.generate(body) if body
            request.headers["Content-type"] = "application/json"
            request.headers["DD-API-KEY"] = @api_key
            request.headers["DD-APPLICATION-KEY"] = @app_key
          end
        end

        next if response.status == 404 && ignore_404

        unless response.success?
          message = "Error #{response.status} during #{method.upcase} #{path}\n"
          message << "request:\n#{JSON.pretty_generate(body)}\nresponse:\n" if body
          message << response.body.encode(message.encoding, invalid: :replace, undef: :replace)
          raise message
        end

        if response.body.empty?
          {}
        else
          JSON.parse(response.body, symbolize_names: true)
        end
      end
    end

    # retry on rate-limits and server errors, giving up after `tries` attempts
    def request_with_retries(path, tries, &block)
      raise ArgumentError, "tries must be > 0" if tries < 1
      response = nil
      tries.times do |i|
        response = Utils.retry Faraday::ConnectionFailed, Faraday::TimeoutError, times: 2, &block

        # we do not count 429s into the "tries", tries are only for real errors
        # so this could loop forever if datadog consistently 429s
        if response.status == 429
          sleep_until_rate_limit_resets(response)
          redo
        end

        last_try = (i == tries - 1)
        break if last_try || response.status < 500
        Kennel.err.puts "Retrying on server error #{response.status} for #{path}"
        sleep retry_backoff_time(i)
      end
      response
    end

    def sleep_until_rate_limit_resets(response)
      limit = response.headers["x-ratelimit-limit"]
      period = response.headers["x-ratelimit-period"]
      reset = response.headers["x-ratelimit-reset"]
      name = response.headers["x-ratelimit-name"]

      message = "Datadog rate limit #{name.inspect} hit"
      message += " (#{limit} requests per #{period} seconds)"
      message += "; sleeping #{reset} seconds before trying again"

      Kennel.err.puts message
      sleep reset.to_f
    end

    # 0:0.1s - 4:2s
    def retry_backoff_time(attempt)
      base = 2**attempt
      0.1 * base * (0.5 + (rand / 2.0))
    end

    # allow caching all requests to speedup/benchmark logic that includes repeated requests
    def with_cache(enabled, key)
      return yield unless enabled
      dir = "tmp/cache"
      FileUtils.mkdir_p(dir) unless File.directory?(dir)
      file = "#{dir}/#{key.delete("/?=")}" # TODO: encode nicely
      if File.exist?(file)
        Marshal.load(File.read(file)) # rubocop:disable Security/MarshalLoad
      else
        result = yield
        File.write(file, Marshal.dump(result))
        result
      end
    end
  end
end
