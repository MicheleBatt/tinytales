# Video veri di prova, fatti con ffmpeg: 2 secondi, pesanti (quasi senza compressione, a gamma piena), già leggeri
# (1 Mbit/s) o con i kbit/s voluti (colori standard).
module SampleVideos
  def self.make(path, heavy: false, kbps: 1000)
    quality = heavy ? %w[-crf 0 -pix_fmt yuvj420p] : [ "-b:v", "#{kbps}k", "-pix_fmt", "yuv420p" ]
    system("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=1080x1920:rate=30", "-f", "lavfi",
           "-i", "sine=frequency=440", "-t", "2", "-c:v", "libx264", "-preset", "ultrafast", *quality, "-c:a", "aac",
           "-shortest", path.to_s, exception: true)
    path
  end
end
