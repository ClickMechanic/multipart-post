# frozen_string_literal: true

#--
# Copyright (c) 2007-2013 Nick Sieger.
# See the file README.txt included with the distribution for
# software license details.
#++

module Multipart
  module Post
    module Parts
      HEADER_NAME_TOKEN = /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/

      # Rejects line breaks and escapes backslashes and double quotes so that a
      # value cannot terminate a quoted parameter or start a new header line.
      def self.escape_header_value(value)
        string = value.to_s
        raise ArgumentError, "CR/LF in MIME header" if string.match?(/[\r\n]/)
        string.gsub(/[\\"]/) { |char| "\\#{char}" }
      end

      def self.validate_header_name(name)
        string = name.to_s
        unless string.match?(HEADER_NAME_TOKEN)
          raise ArgumentError, "Invalid MIME header name: #{string.inspect}"
        end
        string
      end

      def self.validate_boundary(boundary)
        string = boundary.to_s
        raise ArgumentError, "CR/LF in MIME header" if string.match?(/[\r\n]/)
        string
      end

      module Part
        def self.new(boundary, name, value, headers = {})
          headers ||= {} # avoid nil values
          if file?(value)
            FilePart.new(boundary, name, value, headers)
          else
            ParamPart.new(boundary, name, value, headers)
          end
        end

        def self.file?(value)
          value.respond_to?(:content_type) && value.respond_to?(:original_filename)
        end

        def length
          @part.length
        end

        def to_io
          @io
        end
      end

      # Represents a parametric part to be filled with given value.
      class ParamPart
        include Part

        # @param boundary [String]
        # @param name [#to_s]
        # @param value [String]
        # @param headers [Hash] Content-Type and Content-ID are used, if present.
        def initialize(boundary, name, value, headers = {})
          @part = build_part(boundary, name, value, headers)
          @io = StringIO.new(@part)
        end

        def length
          @part.bytesize
        end

        # @param boundary [String]
        # @param name [#to_s]
        # @param value [String]
        # @param headers [Hash] Content-Type is used, if present.
        def build_part(boundary, name, value, headers = {})
          part = String.new
          part << "--#{Parts.validate_boundary(boundary)}\r\n"
          part << "Content-ID: #{Parts.escape_header_value(headers["Content-ID"])}\r\n" if headers["Content-ID"]
          part << "Content-Disposition: form-data; name=\"#{Parts.escape_header_value(name)}\"\r\n"
          part << "Content-Type: #{Parts.escape_header_value(headers["Content-Type"])}\r\n" if headers["Content-Type"]
          part << "\r\n"
          part << "#{value}\r\n"
        end
      end

      # Represents a part to be filled from file IO.
      class FilePart
        include Part

        attr_reader :length

        # @param boundary [String]
        # @param name [#to_s]
        # @param io [IO]
        # @param headers [Hash]
        def initialize(boundary, name, io, headers = {})
          file_length = io.respond_to?(:length) ?  io.length : File.size(io.local_path)
          @head = build_head(boundary, name, io.original_filename, io.content_type, file_length,
                             io.respond_to?(:opts) ? io.opts.merge(headers) : headers)
          @foot = "\r\n"
          @length = @head.bytesize + file_length + @foot.length
          @io = CompositeReadIO.new(StringIO.new(@head), io, StringIO.new(@foot))
        end

        # @param boundary [String]
        # @param name [#to_s]
        # @param filename [String]
        # @param type [String]
        # @param content_len [Integer]
        # @param opts [Hash]
        def build_head(boundary, name, filename, type, content_len, opts = {})
          opts = opts.clone

          trans_encoding = opts.delete("Content-Transfer-Encoding") || "binary"
          content_disposition = opts.delete("Content-Disposition") || "form-data"

          part = String.new
          part << "--#{Parts.validate_boundary(boundary)}\r\n"
          part << "Content-Disposition: #{Parts.escape_header_value(content_disposition)}; " \
                  "name=\"#{Parts.escape_header_value(name)}\"; " \
                  "filename=\"#{Parts.escape_header_value(filename)}\"\r\n"
          part << "Content-Length: #{Integer(content_len)}\r\n"
          if content_id = opts.delete("Content-ID")
            part << "Content-ID: #{Parts.escape_header_value(content_id)}\r\n"
          end

          if opts["Content-Type"] != nil
            part << "Content-Type: #{Parts.escape_header_value(opts["Content-Type"])}\r\n"
          else
            part << "Content-Type: #{Parts.escape_header_value(type)}\r\n"
          end

          part << "Content-Transfer-Encoding: #{Parts.escape_header_value(trans_encoding)}\r\n"

          opts.each do |k, v|
            part << "#{Parts.validate_header_name(k)}: #{Parts.escape_header_value(v)}\r\n"
          end

          part << "\r\n"
        end
      end

      # Represents the epilogue or closing boundary.
      class EpiloguePart
        include Part

        def initialize(boundary)
          @part = String.new("--#{boundary}--\r\n")
          @io = StringIO.new(@part)
        end
      end
    end
  end
end
