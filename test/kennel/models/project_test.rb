# frozen_string_literal: true
require_relative "../../test_helper"

SingleCov.covered!

describe Kennel::Models::Project do
  define_test_classes

  describe ".file_location" do
    let(:plain_project_class) do
      Class.new(Kennel::Models::Project) do
        def self.to_s
          "PlainProject" # to make debugging less confusing
        end
      end
    end

    it "finds the file" do
      TestProject.file_location.must_equal "test/test_helper.rb"
    end

    it "fails if there is no constant and no methods" do
      assert_raises(Kennel::Models::Project::FileLocationNotFound) do
        Class.new(Kennel::Models::Project).file_location
      end
    end

    it "detects the file location when defaults-plain is used" do
      eval <<~EVAL, nil, "dir/foo.rb", 1
        plain_project_class.instance_eval do
          defaults(name: 'bar')
        end
      EVAL
      plain_project_class.file_location.must_equal("dir/foo.rb")
    end

    it "detects the file location when defaults-proc is used" do
      eval <<~EVAL, nil, "dir/foo.rb", 1
        plain_project_class.instance_eval do
          defaults(name: -> { 'bar' })
        end
      EVAL
      plain_project_class.file_location.must_equal("dir/foo.rb")
    end

    it "detects the file location when a custom method is used" do
      eval <<~EVAL, nil, "dir/foo.rb", 1
        plain_project_class.define_method(:my_method) { }
      EVAL
      plain_project_class.file_location.must_equal("dir/foo.rb")
    end

    it "ignores settings-defined methods since they point into the gem" do
      klass = Class.new(Kennel::Models::Project) { settings :runbooks }
      assert_raises(Kennel::Models::Project::FileLocationNotFound) { klass.file_location }
    end

    it "falls through to user methods when a settings-defined method comes first" do
      eval <<~EVAL, nil, "dir/foo.rb", 1
        plain_project_class.define_method(:my_method) { }
      EVAL
      plain_project_class.settings :runbooks
      plain_project_class.stubs(:instance_methods).with(false).returns([:runbooks, :my_method])
      plain_project_class.file_location.must_equal "dir/foo.rb"
    end

    it "uses the file the class is defined in instead of files of mixins that define methods on it" do
      eval <<~EVAL, nil, "dir/mixin.rb", 1
        module Kennel::TestFileLocationMixin
          def self.included(project)
            project.defaults(name: -> { "mixin" })
          end
        end
      EVAL
      eval <<~EVAL, nil, "dir/class.rb", 1
        class Kennel::TestFileLocationProject < Kennel::Models::Project
          include Kennel::TestFileLocationMixin
        end
      EVAL
      Kennel::TestFileLocationProject.file_location.must_equal "dir/class.rb"
    ensure
      Kennel.send(:remove_const, :TestFileLocationProject) if Kennel.const_defined?(:TestFileLocationProject)
      Kennel.send(:remove_const, :TestFileLocationMixin) if Kennel.const_defined?(:TestFileLocationMixin)
    end

    it "falls back to method locations when the constant location is unusable" do
      eval <<~EVAL, nil, "/nix/will/break/you/dir/foo.rb", 1
        class Kennel::TestFileLocationFallback < Kennel::Models::Project; end
      EVAL
      eval <<~EVAL, nil, "dir/bar.rb", 1
        Kennel::TestFileLocationFallback.define_method(:my_method) { }
      EVAL
      Kennel::TestFileLocationFallback.file_location.must_equal "dir/bar.rb"
    ensure
      Kennel.send(:remove_const, :TestFileLocationFallback) if Kennel.const_defined?(:TestFileLocationFallback)
    end

    it "falls back to method locations when the constant has no source location" do
      Object.expects(:const_source_location).with("Foo").returns(nil)
      plain_project_class.stubs(:name).returns("Foo")
      eval <<~EVAL, nil, "dir/foo.rb", 1
        plain_project_class.define_method(:my_method) { }
      EVAL
      plain_project_class.file_location.must_equal "dir/foo.rb"
    end

    it "ignores methods without a source location" do
      plain_project_class.send(:alias_method, :c_hash, :hash) # C methods have no source_location
      eval <<~EVAL, nil, "dir/foo.rb", 1
        plain_project_class.define_method(:my_method) { }
      EVAL
      plain_project_class.file_location.must_equal "dir/foo.rb"
    end

    it "removes bundler root if absolute" do
      eval <<~EVAL, nil, "#{Bundler.root}/dir/foo.rb", 1
        plain_project_class.define_method(:my_method) { }
      EVAL
      plain_project_class.file_location.must_equal "dir/foo.rb"
    end

    it "removes Dir.pwd root if absolute" do
      Bundler.expects(:root).returns("/other")
      eval <<~EVAL, nil, "#{Dir.pwd}/dir/foo.rb", 1
        plain_project_class.define_method(:my_method) { }
      EVAL
      plain_project_class.file_location.must_equal "dir/foo.rb"
    end

    it "fails if no relative root can be found and the resource would have no trace of where it came from" do
      assert_raises(Kennel::Models::Project::FileLocationNotFound) do
        eval <<~EVAL, nil, "/nix/will/break/you/dir/foo.rb", 1
          plain_project_class.define_method(:my_method) { }
        EVAL
        plain_project_class.file_location
      end
    end

    it "caches success" do
      c = TestProject
      c.remove_instance_variable(:@file_location) rescue false # rubocop:disable Style/RescueModifier
      Object.expects(:const_source_location).times(1).with("TestProject").returns(["test/test_helper.rb", 1])
      2.times { c.file_location.must_equal "test/test_helper.rb" }
    end
  end

  describe "#tags" do
    it "uses team" do
      TestProject.new.tags.must_equal ["team:test-team"]
    end
  end

  describe "#mention" do
    it "uses teams mention" do
      TestProject.new.mention.must_equal "@slack-foo"
    end
  end

  describe "#validated_parts" do
    it "returns parts" do
      TestProject.new.validated_parts.size.must_equal 0
    end

    it "raises an error if parts did not return an array" do
      bad_project = TestProject.new(parts: -> {
        Kennel::Models::Monitor.new(self)
      })
      assert_raises(RuntimeError) { bad_project.validated_parts }
        .message.must_equal "Project test_project #parts must return an array of Records"
    end
  end
end
