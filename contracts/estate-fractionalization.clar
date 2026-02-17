;; title: estate-fractionalization
;; version: 1.0.0
;; summary: Real Estate Fractionalization Smart Contract
;; description: Enables tokenization of real estate properties into fractional shares for multiple investors

;; Define error constants
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_INVALID_AMOUNT (err u400))
(define-constant ERR_INSUFFICIENT_SHARES (err u402))
(define-constant ERR_INSUFFICIENT_FUNDS (err u403))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_PROPERTY (err u405))
(define-constant ERR_ZERO_SHARES (err u406))
(define-constant ERR_PROPERTY_NOT_ACTIVE (err u407))
(define-constant ERR_NO_DIVIDENDS (err u408))

;; Define property status constants
(define-constant STATUS_ACTIVE u1)
(define-constant STATUS_INACTIVE u0)

;; Data variables for tracking global state
(define-data-var next-property-id uint u1)
(define-data-var contract-owner principal tx-sender)
(define-data-var total-properties uint u0)

;; Property information structure
(define-map properties
  { property-id: uint }
  {
    owner: principal,
    total-shares: uint,
    shares-sold: uint,
    property-value: uint,
    share-price: uint,
    property-address: (string-ascii 256),
    status: uint,
    created-at: uint,
    total-dividends-paid: uint
  }
)

;; Track individual share ownership
(define-map share-holdings
  { property-id: uint, investor: principal }
  { shares: uint, investment-amount: uint }
)

;; Track total shares owned by each investor across all properties
(define-map investor-portfolio
  { investor: principal }
  { total-investments: uint, properties-count: uint }
)

;; Track dividend history for transparency
(define-map dividend-history
  { property-id: uint, round: uint }
  { amount: uint, per-share: uint, timestamp: uint }
)

;; Track dividend rounds per property
(define-map property-dividend-rounds
  { property-id: uint }
  { current-round: uint }
)

;; Track individual dividend claims
(define-map dividend-claims
  { property-id: uint, investor: principal, round: uint }
  { claimed: bool, amount: uint }
)

;; Create a new property for fractionalization
(define-public (create-property (total-shares uint) (property-value uint) (property-address (string-ascii 256)))
  (let
    (
      (property-id (var-get next-property-id))
      (share-price (/ property-value total-shares))
    )
    (asserts! (> total-shares u0) ERR_ZERO_SHARES)
    (asserts! (> property-value u0) ERR_INVALID_AMOUNT)
    (asserts! (> (len property-address) u0) ERR_INVALID_PROPERTY)
    
    ;; Create property record
    (map-set properties
      { property-id: property-id }
      {
        owner: tx-sender,
        total-shares: total-shares,
        shares-sold: u0,
        property-value: property-value,
        share-price: share-price,
        property-address: property-address,
        status: STATUS_ACTIVE,
        created-at: stacks-block-height,
        total-dividends-paid: u0
      }
    )
    
    ;; Initialize dividend tracking
    (map-set property-dividend-rounds
      { property-id: property-id }
      { current-round: u0 }
    )
    
    ;; Update global counters
    (var-set next-property-id (+ property-id u1))
    (var-set total-properties (+ (var-get total-properties) u1))
    
    (ok property-id)
  )
)

;; Buy shares of a property
(define-public (buy-shares (property-id uint) (shares uint))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) ERR_NOT_FOUND))
      (total-cost (* shares (get share-price property)))
      (current-holding (default-to { shares: u0, investment-amount: u0 } 
                         (map-get? share-holdings { property-id: property-id, investor: tx-sender })))
      (current-portfolio (default-to { total-investments: u0, properties-count: u0 }
                           (map-get? investor-portfolio { investor: tx-sender })))
    )
    (asserts! (is-eq (get status property) STATUS_ACTIVE) ERR_PROPERTY_NOT_ACTIVE)
    (asserts! (> shares u0) ERR_ZERO_SHARES)
    (asserts! (<= (+ (get shares-sold property) shares) (get total-shares property)) ERR_INSUFFICIENT_SHARES)
    
    ;; Transfer STX from buyer to property owner
    (try! (stx-transfer? total-cost tx-sender (get owner property)))
    
    ;; Update share holdings
    (map-set share-holdings
      { property-id: property-id, investor: tx-sender }
      {
        shares: (+ (get shares current-holding) shares),
        investment-amount: (+ (get investment-amount current-holding) total-cost)
      }
    )
    
    ;; Update property shares sold
    (map-set properties
      { property-id: property-id }
      (merge property { shares-sold: (+ (get shares-sold property) shares) })
    )
    
    ;; Update investor portfolio
    (map-set investor-portfolio
      { investor: tx-sender }
      {
        total-investments: (+ (get total-investments current-portfolio) total-cost),
        properties-count: (if (is-eq (get shares current-holding) u0) 
                            (+ (get properties-count current-portfolio) u1)
                            (get properties-count current-portfolio))
      }
    )
    
    (ok shares)
  )
)

;; Transfer shares between investors
(define-public (transfer-shares (property-id uint) (shares uint) (recipient principal))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) ERR_NOT_FOUND))
      (sender-holding (unwrap! (map-get? share-holdings { property-id: property-id, investor: tx-sender }) ERR_NOT_FOUND))
      (recipient-holding (default-to { shares: u0, investment-amount: u0 }
                           (map-get? share-holdings { property-id: property-id, investor: recipient })))
      (share-value (* shares (get share-price property)))
    )
    (asserts! (>= (get shares sender-holding) shares) ERR_INSUFFICIENT_SHARES)
    (asserts! (> shares u0) ERR_ZERO_SHARES)
    (asserts! (not (is-eq tx-sender recipient)) ERR_INVALID_PROPERTY)
    
    ;; Update sender's holdings
    (map-set share-holdings
      { property-id: property-id, investor: tx-sender }
      {
        shares: (- (get shares sender-holding) shares),
        investment-amount: (- (get investment-amount sender-holding) share-value)
      }
    )
    
    ;; Update recipient's holdings
    (map-set share-holdings
      { property-id: property-id, investor: recipient }
      {
        shares: (+ (get shares recipient-holding) shares),
        investment-amount: (+ (get investment-amount recipient-holding) share-value)
      }
    )
    
    (ok shares)
  )
)

;; Distribute dividends to shareholders
(define-public (distribute-dividends (property-id uint) (total-amount uint))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) ERR_NOT_FOUND))
      (dividend-rounds (unwrap! (map-get? property-dividend-rounds { property-id: property-id }) ERR_NOT_FOUND))
      (new-round (+ (get current-round dividend-rounds) u1))
      (per-share-amount (/ total-amount (get shares-sold property)))
    )
    (asserts! (is-eq tx-sender (get owner property)) ERR_UNAUTHORIZED)
    (asserts! (> total-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> (get shares-sold property) u0) ERR_NO_DIVIDENDS)
    
    ;; Record dividend distribution
    (map-set dividend-history
      { property-id: property-id, round: new-round }
      {
        amount: total-amount,
        per-share: per-share-amount,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update dividend round counter
    (map-set property-dividend-rounds
      { property-id: property-id }
      { current-round: new-round }
    )
    
    ;; Update property total dividends paid
    (map-set properties
      { property-id: property-id }
      (merge property { total-dividends-paid: (+ (get total-dividends-paid property) total-amount) })
    )
    
    (ok new-round)
  )
)

;; Claim dividends for a specific property and round
(define-public (claim-dividends (property-id uint) (round uint))
  (let
    (
      (holding (unwrap! (map-get? share-holdings { property-id: property-id, investor: tx-sender }) ERR_NOT_FOUND))
      (dividend-info (unwrap! (map-get? dividend-history { property-id: property-id, round: round }) ERR_NOT_FOUND))
      (property (unwrap! (map-get? properties { property-id: property-id }) ERR_NOT_FOUND))
      (claim-record (default-to { claimed: false, amount: u0 }
                      (map-get? dividend-claims { property-id: property-id, investor: tx-sender, round: round })))
      (dividend-amount (* (get shares holding) (get per-share dividend-info)))
    )
    (asserts! (not (get claimed claim-record)) ERR_ALREADY_EXISTS)
    (asserts! (> (get shares holding) u0) ERR_INSUFFICIENT_SHARES)
    
    ;; Transfer dividends to investor
    (try! (stx-transfer? dividend-amount (get owner property) tx-sender))
    
    ;; Record the claim
    (map-set dividend-claims
      { property-id: property-id, investor: tx-sender, round: round }
      { claimed: true, amount: dividend-amount }
    )
    
    (ok dividend-amount)
  )
)

;; Read-only function to get property information
(define-read-only (get-property (property-id uint))
  (map-get? properties { property-id: property-id })
)

;; Read-only function to get share holdings for an investor
(define-read-only (get-shares (property-id uint) (investor principal))
  (map-get? share-holdings { property-id: property-id, investor: investor })
)

;; Read-only function to get investor portfolio
(define-read-only (get-investor-portfolio (investor principal))
  (map-get? investor-portfolio { investor: investor })
)

;; Read-only function to calculate ownership percentage
(define-read-only (calculate-ownership-percentage (property-id uint) (investor principal))
  (match (map-get? properties { property-id: property-id })
    property
    (match (map-get? share-holdings { property-id: property-id, investor: investor })
      holding
      (if (> (get shares-sold property) u0)
        (some (/ (* (get shares holding) u10000) (get shares-sold property)))
        (some u0)
      )
      none
    )
    none
  )
)

;; Read-only function to get dividend information
(define-read-only (get-dividend-info (property-id uint) (round uint))
  (map-get? dividend-history { property-id: property-id, round: round })
)

;; Read-only function to check dividend claim status
(define-read-only (get-dividend-claim (property-id uint) (investor principal) (round uint))
  (map-get? dividend-claims { property-id: property-id, investor: investor, round: round })
)

;; Read-only function to get current dividend round
(define-read-only (get-current-dividend-round (property-id uint))
  (map-get? property-dividend-rounds { property-id: property-id })
)

;; Read-only function to get total properties count
(define-read-only (get-total-properties)
  (var-get total-properties)
)

;; Read-only function to get contract owner
(define-read-only (get-contract-owner)
  (var-get contract-owner)
)
