;; title: ride-payment-processor
;; version: 1.0.0
;; summary: Processes ride payments automatically for autonomous vehicles
;; description: A comprehensive smart contract managing autonomous vehicle ride payments,
;; maintenance fund allocation, dispute resolution, and profitability tracking without human intervention.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-already-exists (err u203))
(define-constant err-invalid-amount (err u204))
(define-constant err-insufficient-funds (err u205))
(define-constant err-vehicle-inactive (err u206))
(define-constant err-invalid-percentage (err u207))
(define-constant err-dispute-already-resolved (err u208))
(define-constant err-invalid-dispute (err u209))

;; Vehicle status constants
(define-constant status-active u1)
(define-constant status-maintenance u2)
(define-constant status-inactive u3)

;; Dispute status constants
(define-constant dispute-pending u1)
(define-constant dispute-approved u2)
(define-constant dispute-rejected u3)

;; Data Variables
(define-data-var ride-nonce uint u0)
(define-data-var dispute-nonce uint u0)
(define-data-var platform-fee-percentage uint u10) ;; 10%

;; Data Maps

;; Vehicle registry
(define-map vehicles
  { vehicle-id: (string-ascii 50) }
  {
    owner: principal,
    status: uint,
    total-earnings: uint,
    total-expenses: uint,
    maintenance-fund: uint,
    maintenance-allocation: uint, ;; percentage
    registered-at: uint,
    total-rides: uint,
    total-distance: uint
  }
)

;; Ride records
(define-map rides
  { ride-id: uint }
  {
    vehicle-id: (string-ascii 50),
    passenger: principal,
    amount: uint,
    distance: uint,
    timestamp: uint,
    maintenance-allocated: uint,
    platform-fee: uint,
    net-earnings: uint
  }
)

;; Maintenance requests
(define-map maintenance-requests
  { vehicle-id: (string-ascii 50), request-id: uint }
  {
    requester: principal,
    service-type: (string-ascii 100),
    estimated-cost: uint,
    actual-cost: (optional uint),
    requested-at: uint,
    completed-at: (optional uint),
    approved: bool,
    paid: bool
  }
)

;; Dispute records
(define-map disputes
  { dispute-id: uint }
  {
    ride-id: uint,
    passenger: principal,
    reason: (string-ascii 200),
    refund-amount: uint,
    status: uint,
    filed-at: uint,
    resolved-at: (optional uint)
  }
)

;; Vehicle maintenance request counter
(define-map vehicle-maintenance-count
  { vehicle-id: (string-ascii 50) }
  { count: uint }
)

;; Public Functions

;; Register a new autonomous vehicle
(define-public (register-vehicle
    (vehicle-id (string-ascii 50))
    (maintenance-allocation uint))
  (let
    (
      (current-block stacks-block-height)
    )
    (asserts! (is-none (map-get? vehicles { vehicle-id: vehicle-id })) err-already-exists)
    (asserts! (<= maintenance-allocation u100) err-invalid-percentage)
    (asserts! (>= maintenance-allocation u10) err-invalid-percentage)
    
    (map-set vehicles
      { vehicle-id: vehicle-id }
      {
        owner: tx-sender,
        status: status-active,
        total-earnings: u0,
        total-expenses: u0,
        maintenance-fund: u0,
        maintenance-allocation: maintenance-allocation,
        registered-at: current-block,
        total-rides: u0,
        total-distance: u0
      }
    )
    
    (map-set vehicle-maintenance-count { vehicle-id: vehicle-id } { count: u0 })
    (ok true)
  )
)

;; Process ride payment
(define-public (process-ride-payment
    (vehicle-id (string-ascii 50))
    (passenger principal)
    (amount uint)
    (distance uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) err-not-found))
      (ride-id (+ (var-get ride-nonce) u1))
      (platform-fee (/ (* amount (var-get platform-fee-percentage)) u100))
      (maintenance-amount (/ (* amount (get maintenance-allocation vehicle)) u100))
      (net-earnings (- (- amount platform-fee) maintenance-amount))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq (get status vehicle) status-active) err-vehicle-inactive)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Record ride
    (map-set rides
      { ride-id: ride-id }
      {
        vehicle-id: vehicle-id,
        passenger: passenger,
        amount: amount,
        distance: distance,
        timestamp: current-block,
        maintenance-allocated: maintenance-amount,
        platform-fee: platform-fee,
        net-earnings: net-earnings
      }
    )
    
    ;; Update vehicle stats
    (map-set vehicles
      { vehicle-id: vehicle-id }
      (merge vehicle {
        total-earnings: (+ (get total-earnings vehicle) net-earnings),
        maintenance-fund: (+ (get maintenance-fund vehicle) maintenance-amount),
        total-rides: (+ (get total-rides vehicle) u1),
        total-distance: (+ (get total-distance vehicle) distance)
      })
    )
    
    (var-set ride-nonce ride-id)
    (ok ride-id)
  )
)

;; Request maintenance service
(define-public (request-maintenance
    (vehicle-id (string-ascii 50))
    (service-type (string-ascii 100))
    (estimated-cost uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) err-not-found))
      (maint-counter (default-to { count: u0 } (map-get? vehicle-maintenance-count { vehicle-id: vehicle-id })))
      (request-id (+ (get count maint-counter) u1))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq tx-sender (get owner vehicle)) err-unauthorized)
    (asserts! (>= (get maintenance-fund vehicle) estimated-cost) err-insufficient-funds)
    
    (map-set maintenance-requests
      { vehicle-id: vehicle-id, request-id: request-id }
      {
        requester: tx-sender,
        service-type: service-type,
        estimated-cost: estimated-cost,
        actual-cost: none,
        requested-at: current-block,
        completed-at: none,
        approved: true,
        paid: false
      }
    )
    
    (map-set vehicle-maintenance-count
      { vehicle-id: vehicle-id }
      { count: request-id }
    )
    
    ;; Update vehicle status
    (map-set vehicles
      { vehicle-id: vehicle-id }
      (merge vehicle { status: status-maintenance })
    )
    
    (ok request-id)
  )
)

;; Complete maintenance and pay from fund
(define-public (complete-maintenance
    (vehicle-id (string-ascii 50))
    (request-id uint)
    (actual-cost uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) err-not-found))
      (request (unwrap! (map-get? maintenance-requests { vehicle-id: vehicle-id, request-id: request-id }) err-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq tx-sender (get owner vehicle)) err-unauthorized)
    (asserts! (get approved request) err-unauthorized)
    (asserts! (not (get paid request)) err-already-exists)
    (asserts! (>= (get maintenance-fund vehicle) actual-cost) err-insufficient-funds)
    
    ;; Update request
    (map-set maintenance-requests
      { vehicle-id: vehicle-id, request-id: request-id }
      (merge request {
        actual-cost: (some actual-cost),
        completed-at: (some current-block),
        paid: true
      })
    )
    
    ;; Update vehicle
    (map-set vehicles
      { vehicle-id: vehicle-id }
      (merge vehicle {
        maintenance-fund: (- (get maintenance-fund vehicle) actual-cost),
        total-expenses: (+ (get total-expenses vehicle) actual-cost),
        status: status-active
      })
    )
    
    (ok true)
  )
)

;; File dispute for a ride
(define-public (file-dispute
    (ride-id uint)
    (reason (string-ascii 200))
    (refund-amount uint))
  (let
    (
      (ride (unwrap! (map-get? rides { ride-id: ride-id }) err-not-found))
      (dispute-id (+ (var-get dispute-nonce) u1))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq tx-sender (get passenger ride)) err-unauthorized)
    (asserts! (<= refund-amount (get amount ride)) err-invalid-amount)
    
    (map-set disputes
      { dispute-id: dispute-id }
      {
        ride-id: ride-id,
        passenger: tx-sender,
        reason: reason,
        refund-amount: refund-amount,
        status: dispute-pending,
        filed-at: current-block,
        resolved-at: none
      }
    )
    
    (var-set dispute-nonce dispute-id)
    (ok dispute-id)
  )
)

;; Resolve dispute (admin function)
(define-public (resolve-dispute
    (dispute-id uint)
    (approved bool))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (ride (unwrap! (map-get? rides { ride-id: (get ride-id dispute) }) err-not-found))
      (vehicle (unwrap! (map-get? vehicles { vehicle-id: (get vehicle-id ride) }) err-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status dispute) dispute-pending) err-dispute-already-resolved)
    
    ;; Update dispute
    (map-set disputes
      { dispute-id: dispute-id }
      (merge dispute {
        status: (if approved dispute-approved dispute-rejected),
        resolved-at: (some current-block)
      })
    )
    
    ;; If approved, deduct from vehicle earnings
    (if approved
      (map-set vehicles
        { vehicle-id: (get vehicle-id ride) }
        (merge vehicle {
          total-earnings: (- (get total-earnings vehicle) (get refund-amount dispute))
        })
      )
      true
    )
    
    (ok approved)
  )
)

;; Update vehicle status
(define-public (update-vehicle-status
    (vehicle-id (string-ascii 50))
    (new-status uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner vehicle)) err-unauthorized)
    (asserts! (<= new-status status-inactive) err-invalid-amount)
    
    (map-set vehicles
      { vehicle-id: vehicle-id }
      (merge vehicle { status: new-status })
    )
    (ok true)
  )
)

;; Update platform fee (admin only)
(define-public (update-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u30) err-invalid-percentage)
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)

;; Read-Only Functions

;; Get vehicle details
(define-read-only (get-vehicle (vehicle-id (string-ascii 50)))
  (ok (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) err-not-found))
)

;; Get ride details
(define-read-only (get-ride (ride-id uint))
  (ok (unwrap! (map-get? rides { ride-id: ride-id }) err-not-found))
)

;; Get maintenance request
(define-read-only (get-maintenance-request (vehicle-id (string-ascii 50)) (request-id uint))
  (ok (unwrap! (map-get? maintenance-requests { vehicle-id: vehicle-id, request-id: request-id }) err-not-found))
)

;; Get dispute details
(define-read-only (get-dispute (dispute-id uint))
  (ok (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
)

;; Get vehicle profitability
(define-read-only (get-vehicle-profitability (vehicle-id (string-ascii 50)))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) err-not-found))
      (profit (- (get total-earnings vehicle) (get total-expenses vehicle)))
    )
    (ok {
      vehicle-id: vehicle-id,
      total-earnings: (get total-earnings vehicle),
      total-expenses: (get total-expenses vehicle),
      net-profit: profit,
      maintenance-fund: (get maintenance-fund vehicle),
      total-rides: (get total-rides vehicle)
    })
  )
)

;; Get ride nonce
(define-read-only (get-ride-nonce)
  (ok (var-get ride-nonce))
)

;; Get dispute nonce
(define-read-only (get-dispute-nonce)
  (ok (var-get dispute-nonce))
)

;; Get platform fee percentage
(define-read-only (get-platform-fee)
  (ok (var-get platform-fee-percentage))
)

;; Get maintenance request count
(define-read-only (get-maintenance-count (vehicle-id (string-ascii 50)))
  (ok (get count (default-to { count: u0 } (map-get? vehicle-maintenance-count { vehicle-id: vehicle-id }))))
)

