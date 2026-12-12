# frozen_string_literal: true

require 'net/http/post/multipart'
require 'stringio'

# Spec for MIME part-header encoding.
#
# These examples fail while filenames, field names, content types, and part
# headers are copied into the request unchanged. They pass once those values
# reject CR/LF and escape backslashes and double quotes before they are written.
module MimeHeaderInjectionHelpers
  HEADER_TOKEN = /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/

  def upload(body, content_type, filename, opts = {})
    Multipart::Post::UploadIO.new(StringIO.new(body), content_type, filename, opts)
  end

  def file_part(name, filename, content_type, body, headers = {}, opts = {})
    Multipart::Post::Parts::FilePart.new(
      'bound',
      name,
      upload(body, content_type, filename, opts),
      headers
    )
  end

  def part_bytes(part)
    io = part.to_io
    io.rewind if io.respond_to?(:rewind)
    bytes = io.read
    expect(bytes.bytesize).to eq(part.length)
    bytes
  end

  def param_part(name, value, headers = {})
    Multipart::Post::Parts::ParamPart.new('bound', name, value, headers)
  end
end

RSpec.describe 'MIME header injection' do
  include MimeHeaderInjectionHelpers

  let(:injected_filename) { "a.jpg\"; name=\"role" }
  let(:injected_content_type) { "text/plain\"; name=\"role" }
  let(:injected_field_name) { "avatar\"; name=\"role" }

  describe 'file parts' do
    it 'keeps a quote in the browser filename inside the filename parameter' do
      part = file_part('avatar', "subdir/#{injected_filename}", 'text/plain', 'admin')
      bytes = part_bytes(part)

      expect(bytes).to include("Content-Disposition: form-data; name=\"avatar\"; filename=\"a.jpg\\\"; name=\\\"role\"\r\n")
      expect(bytes).not_to include("filename=\"a.jpg\"; name=\"role\"")
      expect(bytes).to include("\r\n\r\nadmin\r\n")
    end

    it 'escapes a backslash in the uploaded filename so it cannot consume the closing quote' do
      filename = "a.jpg\\\"; name=\"role"
      part = file_part('avatar', filename, 'text/plain', 'admin')
      bytes = part_bytes(part)

      expect(bytes).to include("filename=\"a.jpg\\\\\\\"; name=\\\"role\"")
      expect(bytes).to include('name="avatar"')
    end

    it 'rejects carriage returns and line feeds in the uploaded filename' do
      ["a.jpg\r\nX-Injected: yes", "a.jpg\nX-Injected: yes", "a.jpg\rX-Injected: yes", "a.jpg\"\r\nX-Injected: yes"].each do |filename|
        expect { file_part('avatar', filename, 'text/plain', 'admin') }.to raise_error(ArgumentError, 'CR/LF in MIME header')
      end
    end

    it 'escapes quotes in the file content type' do
      part = file_part('avatar', 'a.jpg', injected_content_type, 'admin')
      bytes = part_bytes(part)

      expect(bytes).to include("Content-Type: text/plain\\\"; name=\\\"role\r\n")
      expect(bytes).to include('name="avatar"')
      expect(bytes).not_to include("Content-Type: text/plain\"; name=\"role\r\n")
    end

    it 'rejects carriage returns and line feeds in the file content type' do
      expect {
        file_part('avatar', 'a.jpg', "text/plain\r\nContent-Disposition: form-data; name=\"role\"", 'admin')
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'keeps a quote inside the file field name' do
      part = file_part(injected_field_name, 'a.jpg', 'text/plain', 'admin')
      bytes = part_bytes(part)

      expect(bytes).to include("name=\"avatar\\\"; name=\\\"role\"; filename=\"a.jpg\"")
      expect(bytes).not_to include("name=\"avatar\"; name=\"role\"")
    end

    it 'rejects carriage returns and line feeds in the file field name' do
      expect {
        file_part("avatar\r\nContent-Disposition: form-data; name=\"role\"", 'a.jpg', 'text/plain', 'admin')
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'escapes quotes in a caller-supplied Content-Disposition' do
      part = file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'Content-Disposition' => 'form-data; filename="x')
      bytes = part_bytes(part)

      expect(bytes).to include("Content-Disposition: form-data; filename=\\\"x; name=\"avatar\"; filename=\"a.jpg\"\r\n")
    end

    it 'rejects carriage returns and line feeds in Content-Disposition' do
      expect {
        file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'Content-Disposition' => "form-data\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'escapes quotes in Content-ID and rejects CR/LF there' do
      part = file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'Content-ID' => 'id"; name="role')
      expect(part_bytes(part)).to include("Content-ID: id\\\"; name=\\\"role\r\n")

      expect {
        file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'Content-ID' => "id\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'escapes quotes in Content-Transfer-Encoding and rejects CR/LF there' do
      part = file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'Content-Transfer-Encoding' => 'binary"; x="y')
      expect(part_bytes(part)).to include("Content-Transfer-Encoding: binary\\\"; x=\\\"y\r\n")

      expect {
        file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'Content-Transfer-Encoding' => "binary\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'rejects custom header names that are not a single token' do
      ['Bad Name', 'X-Evil: injected', ''].each do |name|
        expect(name).not_to match(MimeHeaderInjectionHelpers::HEADER_TOKEN)
        expect { file_part('avatar', 'a.jpg', 'text/plain', 'admin', name => 'value') }.to raise_error(ArgumentError, /header name/)
      end
    end

    it 'escapes quotes in custom header values passed as part headers' do
      part = file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'X-Custom' => 'say "hi"')
      bytes = part_bytes(part)

      expect(bytes).to include("X-Custom: say \\\"hi\\\"\r\n")
      expect(bytes).not_to include("X-Custom: say \"hi\"\r\n")
    end

    it 'rejects carriage returns and line feeds in custom header values passed as part headers' do
      expect {
        file_part('avatar', 'a.jpg', 'text/plain', 'admin', 'X-Note' => "ok\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'escapes quotes in custom header values passed through UploadIO opts' do
      part = file_part('avatar', 'a.jpg', 'text/plain', 'admin', {}, 'X-Custom' => 'say "hi"')
      expect(part_bytes(part)).to include("X-Custom: say \\\"hi\\\"\r\n")
    end

    it 'rejects carriage returns and line feeds in custom header values passed through UploadIO opts' do
      expect {
        file_part('avatar', 'a.jpg', 'text/plain', 'admin', {}, 'X-Note' => "ok\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'rejects a custom header name that contains a carriage return or line feed' do
      expect {
        file_part('avatar', 'a.jpg', 'text/plain', 'admin', "X-Note\r\nContent-Disposition" => 'form-data; name="role"')
      }.to raise_error(ArgumentError)
    end

    it 'leaves the uploaded bytes unchanged when they contain quotes and line breaks' do
      body = "admin\r\n\"; name=\"role"
      part = file_part('avatar', 'a.jpg', 'text/plain', body)
      expect(part_bytes(part)).to include("\r\n\r\n#{body}\r\n")
    end
  end

  describe 'parameter parts' do
    it 'keeps a quote inside the parameter field name' do
      bytes = param_part("note\"; name=\"account_id", 'attacker').to_io.read

      expect(bytes).to include("Content-Disposition: form-data; name=\"note\\\"; name=\\\"account_id\"\r\n")
      expect(bytes).not_to include("name=\"note\"; name=\"account_id\"")
      expect(bytes).to include("\r\n\r\nattacker\r\n")
    end

    it 'rejects carriage returns and line feeds in the parameter field name' do
      expect {
        param_part("note\r\nContent-Disposition: form-data; name=\"account_id\"", 'attacker')
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'escapes quotes in a parameter Content-Type and rejects CR/LF there' do
      bytes = param_part('note', 'hello', 'Content-Type' => 'text/plain"; name="role').to_io.read
      expect(bytes).to include("Content-Type: text/plain\\\"; name=\\\"role\r\n")

      expect {
        param_part('note', 'hello', 'Content-Type' => "text/plain\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'escapes quotes in a parameter Content-ID and rejects CR/LF there' do
      bytes = param_part('note', 'hello', 'Content-ID' => 'id"; name="role').to_io.read
      expect(bytes).to include("Content-ID: id\\\"; name=\\\"role\r\n")
      expect(bytes).to include("name=\"note\"")

      expect {
        param_part('note', 'hello', 'Content-ID' => "id\r\nContent-Disposition: form-data; name=\"role\"")
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'keeps quotes and line breaks in the parameter value, after the headers' do
      value = "trusted\r\n\"; name=\"role"
      bytes = param_part('account_id', value).to_io.read

      expect(bytes).to include("name=\"account_id\"\r\n\r\n#{value}\r\n")
      expect(bytes).not_to include("name=\"role\"")
    end
  end

  describe 'Net::HTTP multipart requests' do
    it 'encodes the Rails upload filename on the POST body without adding a second name parameter' do
      avatar = upload('admin', 'text/plain', injected_filename)
      request = Net::HTTP::Post::Multipart.new('/upload', 'account_id' => 'trusted-user', 'avatar' => avatar)
      body = request.body_stream.read

      expect(body).to include("name=\"account_id\"")
      expect(body).to include("Content-Disposition: form-data; name=\"avatar\"; filename=\"a.jpg\\\"; name=\\\"role\"\r\n")
      expect(body).not_to include("filename=\"a.jpg\"; name=\"role\"")
      expect(body).to include("\r\n\r\nadmin\r\n")
      expect(body.bytesize).to eq(request.content_length)
    end

    it 'encodes an array of uploads through the same file-part writer' do
      avatar = upload('admin', 'text/plain', injected_filename)
      request = Net::HTTP::Post::Multipart.new('/upload', 'avatar' => [avatar])
      body = request.body_stream.read

      expect(body).to include("filename=\"a.jpg\\\"; name=\\\"role\"")
      expect(body).not_to include("filename=\"a.jpg\"; name=\"role\"")
    end

    it 'rejects CR/LF in part headers supplied through the multipart parts option' do
      expect {
        Net::HTTP::Post::Multipart.new(
          '/upload',
          { 'note' => 'hello' },
          { parts: { 'note' => { 'Content-Type' => "text/plain\r\nContent-Disposition: form-data; name=\"role\"" } } }
        )
      }.to raise_error(ArgumentError, 'CR/LF in MIME header')
    end

    it 'encodes the same filename on PUT' do
      avatar = upload('admin', 'text/plain', injected_filename)
      request = Net::HTTP::Put::Multipart.new('/upload', 'avatar' => avatar)
      body = request.body_stream.read

      expect(body).to include("filename=\"a.jpg\\\"; name=\\\"role\"")
      expect(body).not_to include("filename=\"a.jpg\"; name=\"role\"")
    end
  end
end
