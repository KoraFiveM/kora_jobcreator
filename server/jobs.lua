-- Jobs created in the Appshell are kept here and registered with kora_core.

KoraJobCreator = KoraJobCreator or {}

local Jobs = {}
KoraJobCreator.jobs = Jobs

local created = {}
Jobs.ready = false

local function normalise(name, raw)
    if type(name) ~= 'string' then
        return nil, 'Enter a job id.'
    end
    if #name > 64 then
        return nil, 'Job ids cannot exceed 64 characters.'
    end
    name = name:lower()
    if #name < 2 or #name > 64 or not name:match('^[a-z][a-z0-9_]*$') then
        return nil, 'Job ids must start with a letter and contain only letters, numbers or underscores.'
    end
    if type(raw) ~= 'table' then
        return nil, 'Enter job details.'
    end

    if type(raw.label) ~= 'string' or #raw.label > 128 then
        return nil, 'Enter a job label up to 128 characters.'
    end
    local label = raw.label:gsub('^%s+', ''):gsub('%s+$', '')
    if label == '' or #label > 128 then
        return nil, 'Enter a job label up to 128 characters.'
    end
    if type(raw.type) ~= 'string' or #raw.type > 32 then
        return nil, 'Enter a valid job type.'
    end
    local jobType = raw.type:lower()
    if not jobType:match('^[a-z][a-z0-9_%-]*$') or #jobType > 32 then
        return nil, 'Enter a valid job type.'
    end
    if type(raw.grades) ~= 'table' then
        return nil, 'Grades must be a JSON array.'
    end

    local count, maxIndex = 0, 0
    for key in pairs(raw.grades) do
        if type(key) ~= 'number' or key < 1 or key % 1 ~= 0 then
            return nil, 'Grades must be a numbered list.'
        end
        count, maxIndex = count + 1, math.max(maxIndex, key)
    end
    if count == 0 or count > 20 or count ~= maxIndex then
        return nil, 'Add between 1 and 20 grades in order.'
    end

    local grades = {}
    for index = 1, count do
        local grade = raw.grades[index]
        if type(grade) ~= 'table' then
            return nil, ('Grade %d is invalid.'):format(index - 1)
        end
        if type(grade.name) ~= 'string' or #grade.name > 64 then
            return nil, ('Enter a name for grade %d up to 64 characters.'):format(index - 1)
        end
        local gradeName = grade.name:gsub('^%s+', ''):gsub('%s+$', '')
        local payment = tonumber(grade.payment)
        if gradeName == '' or #gradeName > 64 then
            return nil, ('Enter a name for grade %d.'):format(index - 1)
        end
        if not Kora.util.isInteger(payment) or payment < 0 or payment > 1000000 then
            return nil, ('Grade %d payment must be a whole number from 0 to 1,000,000.'):format(index - 1)
        end
        grades[index] = { name = gradeName, payment = payment, isboss = grade.isboss == true }
    end

    return {
        label = label,
        type = jobType,
        defaultDuty = raw.defaultDuty == true,
        offDutyPay = raw.offDutyPay == true,
        grades = grades,
    }
end

function Jobs.load()
    local rows, err = Kora.sql.query('SELECT `name`, `definition` FROM `kora_jobcreator_jobs`')
    if err then
        return false, err
    end
    created = {}

    for _, row in ipairs(rows or {}) do
        local decoded, value = pcall(json.decode, row.definition or '')
        local definition, validationErr = normalise(row.name, decoded and value or nil)
        if not definition then
            Kora.logging.warn('jobs.definition_rejected', 'Skipped an invalid saved job', {
                job = tostring(row.name),
                error = tostring(validationErr),
            })
        elseif Kora.shared.get('jobs', row.name) then
            -- A resource-only restart leaves the shared registry populated.
            -- Keep the saved card visible without replacing the live core job.
            created[row.name] = definition
        else
            local called, ok, registerErr = pcall(function()
                return exports.kora_core:registerShared('jobs', row.name, definition)
            end)
            if called and ok then
                created[row.name] = definition
            else
                Kora.logging.warn('jobs.register_failed', 'Could not register a saved job', {
                    job = row.name,
                    error = tostring(called and registerErr or ok),
                })
            end
        end
    end

    Jobs.ready = true
    return true
end

function Jobs.list()
    local list = {}
    for name, definition in pairs(created) do
        list[#list + 1] = {
            name = name,
            label = definition.label,
            type = definition.type,
            grades = definition.grades,
        }
    end
    table.sort(list, function(a, b)
        return a.label:lower() < b.label:lower()
    end)
    return list
end

function Jobs.create(src, raw)
    if not Jobs.ready then
        return false, 'Jobs are still loading.'
    end
    if not KoraJobCreator.state.isAdmin(src) then
        return false, 'Only administrators can create jobs.'
    end
    if type(raw) ~= 'table' then
        return false, 'Invalid job details.'
    end

    local name = type(raw.name) == 'string' and #raw.name <= 64 and raw.name:lower() or nil
    local definition, err = normalise(name, raw)
    if not definition then
        return false, err
    end
    if Kora.shared.get('jobs', name) then
        return false, 'A job with that id already exists.'
    end

    local _, writeErr = Kora.sql.execute(
        'INSERT INTO `kora_jobcreator_jobs` (`name`, `definition`) VALUES (?, ?)',
        { name, json.encode(definition) }
    )
    if writeErr then
        return false, 'Could not save that job.'
    end

    local called, registered, registerErr = pcall(function()
        return exports.kora_core:registerShared('jobs', name, definition)
    end)
    if not called or not registered then
        Kora.sql.execute('DELETE FROM `kora_jobcreator_jobs` WHERE `name` = ?', { name })
        return false, (called and registerErr) or (not called and registered) or 'kora_core rejected that job.'
    end

    created[name] = definition
    return true
end

Kora.callback.register('kora_jobcreator:server:createdJobs', function(src)
    if not KoraJobCreator.state.isAdmin(src) then
        return nil, 'Only administrators can view created jobs.'
    end
    return Jobs.list()
end, { rateLimit = { max = 5, window = 10000 } })

Kora.callback.register('kora_jobcreator:server:createJob', function(src, payload)
    return Jobs.create(src, payload)
end, { rateLimit = { max = 3, window = 30000 } })
