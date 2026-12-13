# Un finto bucket di Cloudflare R2 per VideoDepot: tiene gli oggetti in memoria e ricorda le chiamate.
class FakeVideoDepot
  Object = Struct.new(:key, :last_modified, :body, :content_type)
  Listing = Struct.new(:contents)

  attr_reader :objects, :calls

  def initialize
    @objects = {}
    @calls = []
  end

  def put_object(bucket:, key:, body:, content_type:)
    @calls << [ :put, key ]
    @objects[key] = Object.new(key, Time.current, body.read, content_type)
  end

  def delete_object(bucket:, key:)
    @calls << [ :delete, key ]
    @objects.delete(key)
  end

  def list_objects_v2(bucket:, prefix:)
    Listing.new(@objects.values.select { |object| object.key.start_with?(prefix) })
  end

  def presigned_url(key) = "https://deposito.example/#{key}?firma=prova"

  # Un oggetto rimasto da una pubblicazione interrotta, vecchio quanto si vuole.
  def leftover!(key, age)
    @objects[key] = Object.new(key, age.ago, "vecchio", "video/mp4")
  end
end
