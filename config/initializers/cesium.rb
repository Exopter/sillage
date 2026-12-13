dependencies = JSON.parse(Rails.root.join("package.json").read).fetch("dependencies")
version = [ dependencies.fetch("cesium"), dependencies.fetch("dompurify") ].join("-")
Rails.application.config.x.cesium_base_url = "/vendor/cesium/#{version}/"
