-- Extra hwmon metrics omitted by upstream `hwmon.lua` (which only reads `temp*_input`
-- and `pwm*`), primarily for SFP/SFP+ optical DOM sensors exposed by Linux's `sfp` driver.
local fs = require "nixio.fs"

local function rtrim(s)
  return (string.gsub(s or "", "\n$", ""))
end

local function glob_iter(pattern)
  return fs.glob(pattern) or function() return nil end
end

local function read_num(path)
  local ok, data = pcall(get_contents, path)
  if not ok or not data then
    return nil
  end
  return tonumber(rtrim(data))
end

local function chip_id(hwmon_path)
  local chip_name = rtrim(get_contents(hwmon_path .. "/name"))
  if chip_name == "" then
    chip_name = fs.basename(hwmon_path)
  end

  local real_dev_path, status = fs.realpath(hwmon_path .. "/device")
  if not status then
    local dev_name = fs.basename(real_dev_path)
    local dev_type = fs.basename(fs.dirname(real_dev_path))
    return dev_type .. "_" .. dev_name
  end

  return chip_name
end

local function scrape()
  local metric_power = metric("node_hwmon_power_watts", "gauge")
  local metric_volts = metric("node_hwmon_in_volts", "gauge")
  local metric_amps = metric("node_hwmon_curr_amps", "gauge")
  local metric_alarm = metric("node_hwmon_alarm", "gauge")

  for hwmon_path in glob_iter("/sys/class/hwmon/hwmon*") do
    local chip = chip_id(hwmon_path)
    local seen_power = {}

    for path in glob_iter(hwmon_path .. "/power*_input") do
      local val = read_num(path)
      if val ~= nil then
        local sensor = string.gsub(fs.basename(path), "_input$", "")
        seen_power[sensor] = true
        metric_power({ chip = chip, sensor = sensor }, val / 1000000)
      end
    end

    for path in glob_iter(hwmon_path .. "/power*_average") do
      local sensor = string.gsub(fs.basename(path), "_average$", "")
      if not seen_power[sensor] then
        local val = read_num(path)
        if val ~= nil then
          metric_power({ chip = chip, sensor = sensor }, val / 1000000)
        end
      end
    end

    for path in glob_iter(hwmon_path .. "/in*_input") do
      local val = read_num(path)
      if val ~= nil then
        local sensor = string.gsub(fs.basename(path), "_input$", "")
        metric_volts({ chip = chip, sensor = sensor }, val / 1000)
      end
    end

    for path in glob_iter(hwmon_path .. "/curr*_input") do
      local val = read_num(path)
      if val ~= nil then
        local sensor = string.gsub(fs.basename(path), "_input$", "")
        metric_amps({ chip = chip, sensor = sensor }, val / 1000)
      end
    end

    for path in glob_iter(hwmon_path .. "/*_alarm") do
      local val = read_num(path)
      if val ~= nil then
        local base = string.gsub(fs.basename(path), "_alarm$", "")
        local sensor, kind = string.match(base, "^([^_]+)_(.+)$")
        if not sensor then
          sensor, kind = base, "alarm"
        end
        metric_alarm({ chip = chip, sensor = sensor, type = kind }, val)
      end
    end
  end
end

return { scrape = scrape }
