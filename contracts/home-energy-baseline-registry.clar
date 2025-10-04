;; home-energy-baseline-registry
;; Establishes energy usage baselines for homes with efficiency improvement tracking over time

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-property-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-data (err u103))
(define-constant err-property-exists (err u104))
(define-constant err-insufficient-data (err u105))

;; data maps and vars
(define-map properties 
  { property-id: uint }
  {
    owner: principal,
    address: (string-ascii 256),
    property-type: (string-ascii 64),
    square-footage: uint,
    year-built: uint,
    baseline-kwh: uint,
    baseline-period: uint,
    registration-timestamp: uint,
    is-verified: bool,
    verification-timestamp: (optional uint)
  }
)

(define-map property-consumption-history
  { property-id: uint, period: uint }
  {
    total-consumption: uint,
    peak-consumption: uint,
    average-daily: uint,
    heating-consumption: uint,
    cooling-consumption: uint,
    other-consumption: uint,
    recorded-timestamp: uint,
    data-source: (string-ascii 32)
  }
)

(define-map baseline-calculations
  { property-id: uint }
  {
    seasonal-summer: uint,
    seasonal-winter: uint,
    seasonal-spring: uint,
    seasonal-fall: uint,
    efficiency-score: uint,
    comparison-percentile: uint,
    last-updated: uint
  }
)

(define-map property-owners
  { owner: principal }
  { property-ids: (list 50 uint) }
)

(define-map authorized-data-providers
  { provider: principal }
  { is-authorized: bool, provider-type: (string-ascii 64) }
)

(define-data-var property-counter uint u0)
(define-data-var total-properties uint u0)
(define-data-var contract-paused bool false)

;; private functions
(define-private (is-property-owner (property-id uint) (user principal))
  (match (map-get? properties { property-id: property-id })
    property-data (is-eq (get owner property-data) user)
    false
  )
)

(define-private (is-authorized-provider (user principal))
  (match (map-get? authorized-data-providers { provider: user })
    provider-data (get is-authorized provider-data)
    false
  )
)

(define-private (calculate-efficiency-score (property-id uint))
  (let (
    (property-data (unwrap! (map-get? properties { property-id: property-id }) u0))
    (baseline-kwh (get baseline-kwh property-data))
    (square-footage (get square-footage property-data))
  )
    (if (> square-footage u0)
      (/ (* baseline-kwh u1000) square-footage)
      u0
    )
  )
)

(define-private (update-property-list (owner principal) (property-id uint))
  (let (
    (current-list (default-to (list) (get property-ids (map-get? property-owners { owner: owner }))))
  )
    (map-set property-owners
      { owner: owner }
      { property-ids: (unwrap! (as-max-len? (append current-list property-id) u50) false) }
    )
    true
  )
)

(define-private (validate-consumption-data (consumption uint) (square-footage uint))
  (and 
    (> consumption u0)
    (< consumption u1000000)
    (> square-footage u0)
    (< (/ consumption square-footage) u1000)
  )
)

;; public functions
(define-public (register-property 
  (address (string-ascii 256))
  (property-type (string-ascii 64))
  (square-footage uint)
  (year-built uint)
  (baseline-kwh uint)
  (baseline-period uint)
)
  (let (
    (property-id (+ (var-get property-counter) u1))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (not (var-get contract-paused)) (err u106))
    (asserts! (> square-footage u0) err-invalid-data)
    (asserts! (> year-built u1800) err-invalid-data)
    (asserts! (< year-built u2030) err-invalid-data)
    (asserts! (validate-consumption-data baseline-kwh square-footage) err-invalid-data)
    (asserts! (> baseline-period u0) err-invalid-data)
    
    (map-set properties
      { property-id: property-id }
      {
        owner: tx-sender,
        address: address,
        property-type: property-type,
        square-footage: square-footage,
        year-built: year-built,
        baseline-kwh: baseline-kwh,
        baseline-period: baseline-period,
        registration-timestamp: current-timestamp,
        is-verified: false,
        verification-timestamp: none
      }
    )
    
    (update-property-list tx-sender property-id)
    (var-set property-counter property-id)
    (var-set total-properties (+ (var-get total-properties) u1))
    
    (ok property-id)
  )
)

(define-public (update-baseline 
  (property-id uint)
  (new-baseline-kwh uint)
  (new-baseline-period uint)
)
  (let (
    (property-data (unwrap! (map-get? properties { property-id: property-id }) err-property-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-property-owner property-id tx-sender) err-unauthorized)
    (asserts! (validate-consumption-data new-baseline-kwh (get square-footage property-data)) err-invalid-data)
    (asserts! (> new-baseline-period u0) err-invalid-data)
    
    (map-set properties
      { property-id: property-id }
      (merge property-data {
        baseline-kwh: new-baseline-kwh,
        baseline-period: new-baseline-period
      })
    )
    
    (ok true)
  )
)

(define-public (record-consumption-data
  (property-id uint)
  (period uint)
  (total-consumption uint)
  (peak-consumption uint)
  (heating-consumption uint)
  (cooling-consumption uint)
  (other-consumption uint)
  (data-source (string-ascii 32))
)
  (let (
    (property-data (unwrap! (map-get? properties { property-id: property-id }) err-property-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (average-daily (/ total-consumption (if (> period u0) period u1)))
  )
    (asserts! 
      (or 
        (is-property-owner property-id tx-sender)
        (is-authorized-provider tx-sender)
      ) 
      err-unauthorized
    )
    (asserts! (validate-consumption-data total-consumption (get square-footage property-data)) err-invalid-data)
    (asserts! (>= total-consumption (+ heating-consumption cooling-consumption other-consumption)) err-invalid-data)
    
    (map-set property-consumption-history
      { property-id: property-id, period: period }
      {
        total-consumption: total-consumption,
        peak-consumption: peak-consumption,
        average-daily: average-daily,
        heating-consumption: heating-consumption,
        cooling-consumption: cooling-consumption,
        other-consumption: other-consumption,
        recorded-timestamp: current-timestamp,
        data-source: data-source
      }
    )
    
    (ok true)
  )
)

(define-public (calculate-baseline-metrics (property-id uint))
  (let (
    (property-data (unwrap! (map-get? properties { property-id: property-id }) err-property-not-found))
    (efficiency-score (calculate-efficiency-score property-id))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! 
      (or 
        (is-property-owner property-id tx-sender)
        (is-authorized-provider tx-sender)
        (is-eq tx-sender contract-owner)
      ) 
      err-unauthorized
    )
    
    (map-set baseline-calculations
      { property-id: property-id }
      {
        seasonal-summer: u0,
        seasonal-winter: u0,
        seasonal-spring: u0,
        seasonal-fall: u0,
        efficiency-score: efficiency-score,
        comparison-percentile: u50,
        last-updated: current-timestamp
      }
    )
    
    (ok efficiency-score)
  )
)

(define-public (verify-property (property-id uint))
  (let (
    (property-data (unwrap! (map-get? properties { property-id: property-id }) err-property-not-found))
    (current-timestamp (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set properties
      { property-id: property-id }
      (merge property-data {
        is-verified: true,
        verification-timestamp: (some current-timestamp)
      })
    )
    
    (ok true)
  )
)

(define-public (authorize-data-provider (provider principal) (provider-type (string-ascii 64)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-data-providers
      { provider: provider }
      { is-authorized: true, provider-type: provider-type }
    )
    
    (ok true)
  )
)

(define-public (revoke-data-provider (provider principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-data-providers
      { provider: provider }
      { is-authorized: false, provider-type: "" }
    )
    
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

;; read-only functions
(define-read-only (get-property (property-id uint))
  (map-get? properties { property-id: property-id })
)

(define-read-only (get-consumption-data (property-id uint) (period uint))
  (map-get? property-consumption-history { property-id: property-id, period: period })
)

(define-read-only (get-baseline-metrics (property-id uint))
  (map-get? baseline-calculations { property-id: property-id })
)

(define-read-only (get-owner-properties (owner principal))
  (get property-ids (map-get? property-owners { owner: owner }))
)

(define-read-only (get-total-properties)
  (var-get total-properties)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

(define-read-only (get-provider-status (provider principal))
  (map-get? authorized-data-providers { provider: provider })
)
