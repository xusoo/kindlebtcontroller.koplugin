-- bluetooth_state_manager.lua (standalone file, shareable between the plugin and patches)
local UIManager = require("ui/uimanager")

local BluetoothStateManager = {
    _instance = nil,
    _state_cache = { value = false, timestamp = 0 },
    CACHE_TTL = 2, -- state cache TTL in seconds
    _listeners = {}, -- state change listeners
}

-- Get the singleton instance
function BluetoothStateManager:getInstance()
    if not self._instance then
        self._instance = setmetatable({}, { __index = self })
        self._instance:init()
    end
    return self._instance
end

function BluetoothStateManager:init()
    -- Initial detection
    self:_updateState()
    -- Optional: start periodic refresh (e.g. check every 10 seconds)
    self:_startAutoRefresh(10)
end

-- Core: thread-safe single entry point for reading state
function BluetoothStateManager:isOn()
    local now = os.time()

    -- Use the cache to avoid calling the system command too often
    if now - self._state_cache.timestamp < self.CACHE_TTL then
        return self._state_cache.value
    end

    -- Update the state under a lock (simple file-lock implementation)
    local lock_acquired = self:_withLock(function()
        self:_updateState()
    end)

    return self._state_cache.value
end

function BluetoothStateManager:getStateValue()
    local status, result = pcall(function()
        -- Use a non-blocking call with a timeout
        local cmd = "timeout 1 lipc-get-prop com.lab126.btfd BTstate 2>/dev/null || echo '0'"
        local f = io.popen(cmd)
        if not f then return "0" end
        local content = f:read("*all") or "0"
        f:close()
        return content
    end)

    return (status and tonumber(result)) or 0
end

-- Private method: actually detect the Bluetooth state
function BluetoothStateManager:_updateState()
    local new_value = self:getStateValue() > 0

    -- Only update the cache and notify listeners when the state actually changes
    if new_value ~= self._state_cache.value then
        self._state_cache.value = new_value
        self._state_cache.timestamp = os.time()
        self:_notifyListeners(new_value)
    else
        self._state_cache.timestamp = os.time() -- just refresh the timestamp
    end
end

-- Simple file lock to prevent concurrent detection conflicts
function BluetoothStateManager:_withLock(callback)
    local lock_file = "/tmp/koreader_bt_lock"
    local max_retry = 3

    for i = 1, max_retry do
        local fd = io.open(lock_file, "w")
        if fd then
            fd:write("1")
            fd:close()

            -- Run the critical section
            pcall(callback)

            -- Release the lock
            os.remove(lock_file)
            return true
        end
        os.execute("usleep " .. tostring(100000 * i)) -- increasing backoff delay
    end

    -- Failed to acquire the lock; still run the callback but without thread-safety guarantees
    pcall(callback)
    return false
end

-- State change notification (observer pattern)
function BluetoothStateManager:addListener(id, callback)
    self._listeners[id] = callback
end

function BluetoothStateManager:removeListener(id)
    self._listeners[id] = nil
end

function BluetoothStateManager:_notifyListeners(new_state)
    for id, callback in pairs(self._listeners) do
        pcall(callback, new_state)
    end
end

-- Periodically auto-refresh the Bluetooth state
function BluetoothStateManager:_startAutoRefresh(interval)
    self._auto_refresh_active = true
    UIManager:scheduleIn(interval, function()
        if not self._auto_refresh_active then return end
        self:_updateState()
        self:_startAutoRefresh(interval)
    end)
end

function BluetoothStateManager:stopAutoRefresh()
    self._auto_refresh_active = false
end

return BluetoothStateManager
