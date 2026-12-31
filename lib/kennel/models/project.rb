# frozen_string_literal: true
module Kennel
  module Models
    class Project < Base
      class FileLocationNotFound < StandardError
      end

      GEM_LIB = File.expand_path("..", __dir__)

      settings :team, :parts, :tags, :mention, :name, :kennel_id
      defaults(
        tags: -> { team.tags },
        mention: -> { team.mention }
      )

      def self.file_location
        @file_location ||=
          file_location_from_constant ||
          file_location_from_methods ||
          raise(FileLocationNotFound, "Unable to find file_location for #{name}")
      end

      def validated_parts
        all = filter_parts(parts)
        unless all.is_a?(Array) && all.all?(Record)
          raise "Project #{kennel_id} #parts must return an array of Records"
        end

        validate_parts(all)
        all
      end

      private

      # where the class was defined, stable even when mixins add methods from other files via `defaults`/`settings`
      private_class_method def self.file_location_from_constant
        return unless name
        return unless (location = Object.const_source_location(name)&.first)
        find_relative_path(location)
      end

      # for classes that were not assigned to a constant, guess from where their methods were defined
      private_class_method def self.file_location_from_methods
        instance_methods(false).detect do |method|
          next unless (location = instance_method(method).source_location&.first) # uncovered

          # methods created by `settings` point inside this gem, which is not the project file
          next if location.start_with?(GEM_LIB)

          next unless (path = find_relative_path(location))

          return path
        end
      end

      private_class_method def self.find_relative_path(path)
        return path unless File.absolute_path?(path)
        path.dup.sub!("#{Bundler.root}/", "") || path.dup.sub!("#{Dir.pwd}/", "")
      end

      # hook for users to add custom filtering via `prepend`
      def filter_parts(parts)
        parts
      end

      # hook for users to add custom validations via `prepend`
      def validate_parts(parts)
      end
    end
  end
end
