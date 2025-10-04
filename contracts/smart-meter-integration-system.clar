;; smart-meter-integration-system
;; Integrate with smart meters for real-time energy consumption monitoring and peak usage alerts

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-meter-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-data (err u203))
(define-constant err-meter-exists (err u204))
(define-constant err-property-not-found (err u205))
(define-constant err-reading-too-old (err u206))
(define-constant err-invalid-reading (err u207))
(define-constant max-peak-threshold u10000)
(define-constant min-reading-interval u300) ;; 5 minutes minimum
(define-constant max-reading-age u86400) ;; 24 hours maximum

;; data maps and vars
(define-map smart-meters
  { meter-id: (string-ascii 64) }
  {
    property-id: uint,
    owner: principal,
    meter-type: (string-ascii 32),
    manufacturer: (string-ascii 64),
    model: (string-ascii 64),
    firmware-version: (string-ascii 32),
    installation-date: uint,
    last-reading-timestamp: uint,
    is-active: bool,
    is-verified: bool,
    peak-usage-threshold: uint,
    alert-enabled: bool
  }
)

(define-map meter-readings
  { meter-id: (string-ascii 64), timestamp: uint }
  {
    current-reading: uint,
    voltage: uint,
    frequency: uint,
    power-factor: uint,
    total-energy: uint,
    peak-demand: uint,
    temperature: uint,
    signal-strength: uint,
    data-quality: uint,
    reading-source: (string-ascii 32)
  }
)

(define-map real-time-consumption
  { meter-id: (string-ascii 64) }
  {
    current-usage: uint,
    instantaneous-power: uint,
    daily-consumption: uint,
    weekly-consumption: uint,
    monthly-consumption: uint,
    last-updated: uint,
    status: (string-ascii 32)
  }
)

(define-map peak-usage-alerts
  { alert-id: uint }
  {
    meter-id: (string-ascii 64),
    property-id: uint,
    alert-timestamp: uint,
    peak-value: uint,
    threshold-exceeded: uint,
    duration-minutes: uint,
    severity-level: uint,
    is-resolved: bool,
    resolution-timestamp: (optional uint)
  }
)

(define-map meter-connectivity
  { meter-id: (string-ascii 64) }
  {
    connection-status: (string-ascii 32),
    last-heartbeat: uint,
    connection-quality: uint,
    offline-duration: uint,
    total-downtime: uint,
    reconnection-count: uint
  }
)

(define-map authorized-integrators
  { integrator: principal }
  {
    is-authorized: bool,
    integration-type: (string-ascii 64),
    permissions: uint
  }
)

(define-map meter-validation-queue
  { meter-id: (string-ascii 64) }
  {
    validation-status: (string-ascii 32),
    submission-timestamp: uint,
    validator-assigned: (optional principal),
    validation-notes: (string-ascii 256)
  }
)

(define-data-var total-meters uint u0)
(define-data-var alert-counter uint u0)
(define-data-var system-maintenance bool false)
(define-data-var global-peak-threshold uint u8000)

;; private functions
(define-private (is-meter-owner (meter-id (string-ascii 64)) (user principal))
  (match (map-get? smart-meters { meter-id: meter-id })
    meter-data (is-eq (get owner meter-data) user)
    false
  )
)

(define-private (is-authorized-integrator (user principal))
  (match (map-get? authorized-integrators { integrator: user })
    integrator-data (get is-authorized integrator-data)
    false
  )
)

(define-private (validate-reading-data (reading uint) (voltage uint) (frequency uint))
  (and
    (> reading u0)
    (< reading u1000000)
    (>= voltage u200)
    (<= voltage u250)
    (>= frequency u45)
    (<= frequency u65)
  )
)

(define-private (calculate-power-consumption (current-reading uint) (previous-reading uint) (time-interval uint))
  (if (and (> current-reading previous-reading) (> time-interval u0))
    (/ (- current-reading previous-reading) time-interval)
    u0
  )
)

(define-private (check-peak-usage (meter-id (string-ascii 64)) (current-usage uint))
  (match (map-get? smart-meters { meter-id: meter-id })
    meter-data (and 
      (get alert-enabled meter-data)
      (> current-usage (get peak-usage-threshold meter-data))
    )
    false
  )
)

(define-private (generate-peak-alert (meter-id (string-ascii 64)) (peak-value uint) (threshold uint))
  (let (
    (alert-id (+ (var-get alert-counter) u1))
    (meter-data (unwrap! (map-get? smart-meters { meter-id: meter-id }) u0))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (map-set peak-usage-alerts
      { alert-id: alert-id }
      {
        meter-id: meter-id,
        property-id: (get property-id meter-data),
        alert-timestamp: current-timestamp,
        peak-value: peak-value,
        threshold-exceeded: (- peak-value threshold),
        duration-minutes: u1,
        severity-level: (if (> peak-value (* threshold u2)) u3 u2),
        is-resolved: false,
        resolution-timestamp: none
      }
    )
    (var-set alert-counter alert-id)
    alert-id
  )
)

(define-private (update-connectivity-status (meter-id (string-ascii 64)) (status (string-ascii 32)))
  (let (
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (current-data (map-get? meter-connectivity { meter-id: meter-id }))
  )
    (map-set meter-connectivity
      { meter-id: meter-id }
      (merge 
        (default-to {
          connection-status: "offline",
          last-heartbeat: u0,
          connection-quality: u0,
          offline-duration: u0,
          total-downtime: u0,
          reconnection-count: u0
        } current-data)
        {
          connection-status: status,
          last-heartbeat: current-timestamp
        }
      )
    )
    true
  )
)

;; public functions
(define-public (register-smart-meter
  (meter-id (string-ascii 64))
  (property-id uint)
  (meter-type (string-ascii 32))
  (manufacturer (string-ascii 64))
  (model (string-ascii 64))
  (firmware-version (string-ascii 32))
  (peak-usage-threshold uint)
)
  (let (
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (not (var-get system-maintenance)) (err u208))
    (asserts! (is-none (map-get? smart-meters { meter-id: meter-id })) err-meter-exists)
    (asserts! (> property-id u0) err-invalid-data)
    (asserts! (and (> peak-usage-threshold u0) (<= peak-usage-threshold max-peak-threshold)) err-invalid-data)
    
    (map-set smart-meters
      { meter-id: meter-id }
      {
        property-id: property-id,
        owner: tx-sender,
        meter-type: meter-type,
        manufacturer: manufacturer,
        model: model,
        firmware-version: firmware-version,
        installation-date: current-timestamp,
        last-reading-timestamp: u0,
        is-active: true,
        is-verified: false,
        peak-usage-threshold: peak-usage-threshold,
        alert-enabled: true
      }
    )
    
    (map-set meter-validation-queue
      { meter-id: meter-id }
      {
        validation-status: "pending",
        submission-timestamp: current-timestamp,
        validator-assigned: none,
        validation-notes: ""
      }
    )
    
    (update-connectivity-status meter-id "registered")
    (var-set total-meters (+ (var-get total-meters) u1))
    
    (ok meter-id)
  )
)

(define-public (submit-meter-reading
  (meter-id (string-ascii 64))
  (current-reading uint)
  (voltage uint)
  (frequency uint)
  (power-factor uint)
  (total-energy uint)
  (temperature uint)
  (signal-strength uint)
  (reading-source (string-ascii 32))
)
  (let (
    (meter-data (unwrap! (map-get? smart-meters { meter-id: meter-id }) err-meter-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (last-reading-time (get last-reading-timestamp meter-data))
    (time-since-last (if (> last-reading-time u0) (- current-timestamp last-reading-time) u0))
  )
    (asserts! 
      (or 
        (is-meter-owner meter-id tx-sender)
        (is-authorized-integrator tx-sender)
      ) 
      err-unauthorized
    )
    (asserts! (get is-active meter-data) err-invalid-data)
    (asserts! (validate-reading-data current-reading voltage frequency) err-invalid-reading)
    (asserts! (>= time-since-last min-reading-interval) err-invalid-data)
    
    ;; Store the reading
    (map-set meter-readings
      { meter-id: meter-id, timestamp: current-timestamp }
      {
        current-reading: current-reading,
        voltage: voltage,
        frequency: frequency,
        power-factor: power-factor,
        total-energy: total-energy,
        peak-demand: current-reading,
        temperature: temperature,
        signal-strength: signal-strength,
        data-quality: (if (>= signal-strength u70) u95 u75),
        reading-source: reading-source
      }
    )
    
    ;; Update meter status
    (map-set smart-meters
      { meter-id: meter-id }
      (merge meter-data {
        last-reading-timestamp: current-timestamp
      })
    )
    
    ;; Check for peak usage and generate alert if needed
    (if (check-peak-usage meter-id current-reading)
      (unwrap-panic (ok (generate-peak-alert meter-id current-reading (get peak-usage-threshold meter-data))))
      u0
    )
    
    (update-connectivity-status meter-id "online")
    (ok true)
  )
)

(define-public (update-real-time-consumption
  (meter-id (string-ascii 64))
  (current-usage uint)
  (instantaneous-power uint)
  (daily-consumption uint)
  (weekly-consumption uint)
  (monthly-consumption uint)
)
  (let (
    (meter-data (unwrap! (map-get? smart-meters { meter-id: meter-id }) err-meter-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! 
      (or 
        (is-meter-owner meter-id tx-sender)
        (is-authorized-integrator tx-sender)
      ) 
      err-unauthorized
    )
    (asserts! (get is-active meter-data) err-invalid-data)
    
    (map-set real-time-consumption
      { meter-id: meter-id }
      {
        current-usage: current-usage,
        instantaneous-power: instantaneous-power,
        daily-consumption: daily-consumption,
        weekly-consumption: weekly-consumption,
        monthly-consumption: monthly-consumption,
        last-updated: current-timestamp,
        status: "updated"
      }
    )
    
    (ok true)
  )
)

(define-public (configure-peak-alerts
  (meter-id (string-ascii 64))
  (new-threshold uint)
  (enable-alerts bool)
)
  (let (
    (meter-data (unwrap! (map-get? smart-meters { meter-id: meter-id }) err-meter-not-found))
  )
    (asserts! (is-meter-owner meter-id tx-sender) err-unauthorized)
    (asserts! (<= new-threshold max-peak-threshold) err-invalid-data)
    
    (map-set smart-meters
      { meter-id: meter-id }
      (merge meter-data {
        peak-usage-threshold: new-threshold,
        alert-enabled: enable-alerts
      })
    )
    
    (ok true)
  )
)

(define-public (resolve-peak-alert (alert-id uint))
  (let (
    (alert-data (unwrap! (map-get? peak-usage-alerts { alert-id: alert-id }) (err u209)))
    (meter-data (unwrap! (map-get? smart-meters { meter-id: (get meter-id alert-data) }) err-meter-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! 
      (or 
        (is-eq tx-sender (get owner meter-data))
        (is-authorized-integrator tx-sender)
      ) 
      err-unauthorized
    )
    (asserts! (not (get is-resolved alert-data)) err-invalid-data)
    
    (map-set peak-usage-alerts
      { alert-id: alert-id }
      (merge alert-data {
        is-resolved: true,
        resolution-timestamp: (some current-timestamp)
      })
    )
    
    (ok true)
  )
)

(define-public (verify-meter (meter-id (string-ascii 64)))
  (let (
    (meter-data (unwrap! (map-get? smart-meters { meter-id: meter-id }) err-meter-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set smart-meters
      { meter-id: meter-id }
      (merge meter-data {
        is-verified: true
      })
    )
    
    (map-set meter-validation-queue
      { meter-id: meter-id }
      {
        validation-status: "verified",
        submission-timestamp: current-timestamp,
        validator-assigned: (some tx-sender),
        validation-notes: "Meter verified and approved for operation"
      }
    )
    
    (ok true)
  )
)

(define-public (authorize-integrator (integrator principal) (integration-type (string-ascii 64)) (permissions uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-integrators
      { integrator: integrator }
      {
        is-authorized: true,
        integration-type: integration-type,
        permissions: permissions
      }
    )
    
    (ok true)
  )
)

(define-public (deactivate-meter (meter-id (string-ascii 64)))
  (let (
    (meter-data (unwrap! (map-get? smart-meters { meter-id: meter-id }) err-meter-not-found))
  )
    (asserts! 
      (or 
        (is-meter-owner meter-id tx-sender)
        (is-eq tx-sender contract-owner)
      ) 
      err-unauthorized
    )
    
    (map-set smart-meters
      { meter-id: meter-id }
      (merge meter-data {
        is-active: false
      })
    )
    
    (update-connectivity-status meter-id "deactivated")
    (ok true)
  )
)

(define-public (enable-maintenance-mode)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set system-maintenance true)
    (ok true)
  )
)

(define-public (disable-maintenance-mode)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set system-maintenance false)
    (ok true)
  )
)

;; read-only functions
(define-read-only (get-smart-meter (meter-id (string-ascii 64)))
  (map-get? smart-meters { meter-id: meter-id })
)

(define-read-only (get-meter-reading (meter-id (string-ascii 64)) (timestamp uint))
  (map-get? meter-readings { meter-id: meter-id, timestamp: timestamp })
)

(define-read-only (get-real-time-consumption (meter-id (string-ascii 64)))
  (map-get? real-time-consumption { meter-id: meter-id })
)

(define-read-only (get-peak-alert (alert-id uint))
  (map-get? peak-usage-alerts { alert-id: alert-id })
)

(define-read-only (get-connectivity-status (meter-id (string-ascii 64)))
  (map-get? meter-connectivity { meter-id: meter-id })
)

(define-read-only (get-validation-status (meter-id (string-ascii 64)))
  (map-get? meter-validation-queue { meter-id: meter-id })
)

(define-read-only (get-total-meters)
  (var-get total-meters)
)

(define-read-only (get-alert-counter)
  (var-get alert-counter)
)

(define-read-only (is-system-maintenance)
  (var-get system-maintenance)
)

(define-read-only (get-integrator-status (integrator principal))
  (map-get? authorized-integrators { integrator: integrator })
)
