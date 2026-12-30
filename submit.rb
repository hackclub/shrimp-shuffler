require 'securerandom'

# Public icon submissions. Records are created without `Active`, so nothing is
# shown or shuffled in until someone approves it in Airtable.
module Submission
  MAX_BYTES = 2 * 1024 * 1024
  PER_HOUR = 5
  TYPES = {
    "\x89PNG\r\n\x1a\n".b => ['png', 'image/png'],
    "\xff\xd8\xff".b => ['jpg', 'image/jpeg'],
    'GIF87a'.b => ['gif', 'image/gif'],
    'GIF89a'.b => ['gif', 'image/gif']
  }.freeze

  @hits = {}
  @lock = Mutex.new

  class << self
    def type_of(head) = TYPES.find { |magic, _| head.to_s.b.start_with?(magic) }&.last

    def allow?(ip, now = Time.now)
      @lock.synchronize do
        @hits.each_value { |times| times.reject! { |t| now - t > 3600 } }
        @hits.reject! { |_, times| times.empty? }
        times = (@hits[ip] ||= [])
        next false if times.size >= PER_HOUR

        times << now
        true
      end
    end

    def upload(path, ext, mime)
      uri = URI('https://cdn.hackclub.com/api/v4/upload')
      req = Net::HTTP::Post.new(uri)
      req['Authorization'] = "Bearer #{ENV['HACKCLUB_CDN_API_KEY']}"
      File.open(path, 'rb') do |file|
        req.set_form([['file', file, { filename: "#{SecureRandom.hex(8)}.#{ext}", content_type: mime }]], 'multipart/form-data')
        res = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) { |http| http.request(req) }
        raise "CDN upload failed: #{res.code}" unless res.is_a?(Net::HTTPSuccess)

        JSON.parse(res.body).fetch('url')
      end
    end

    # returns [status, message]
    def call(params, ip)
      name = params['name'].to_s.strip
      creator = params['creator'].to_s.strip
      file = params['icon']
      return [400, 'give it a name (60 characters max).'] if name.empty? || name.length > 60
      return [400, 'tell us who made it (60 characters max).'] if creator.empty? || creator.length > 60
      return [400, 'attach an image.'] unless file.is_a?(Hash) && file[:tempfile]

      path = file[:tempfile].path
      return [400, 'that image is over 2 MB.'] if File.size(path) > MAX_BYTES

      ext, mime = type_of(File.binread(path, 8))
      return [400, 'png, jpg or gif only.'] unless ext
      return [429, 'too many submissions, try again in an hour.'] unless allow?(ip)

      url = upload(path, ext, mime)
      CommunityLogo.create('Name' => name, 'Icon – Creator' => creator, 'Slack Icon' => [{ 'url' => url }])
      [200, "got it! it'll show up once someone at HQ approves it."]
    end
  end
end

get '/submit' do
  erb :submit
end

post '/submit' do
  code, @message = Submission.call(params, request.ip)
  status code
  erb :submit
rescue StandardError => e
  warn "submission failed: #{e.class}: #{e.message}"
  status 502
  @message = "something broke on our end, try again later."
  erb :submit
end
