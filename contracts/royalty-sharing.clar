;; Royaltix - Blockchain Royalty Sharing Smart Contract
;; This contract enables creators to register content and automatically distribute royalties

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_AMOUNT (err u400))
(define-constant ERR_INVALID_PERCENTAGE (err u402))
(define-constant ERR_INSUFFICIENT_FUNDS (err u403))
(define-constant ERR_INVALID_BENEFICIARY (err u405))
(define-constant ERR_TRANSFER_FAILED (err u406))
(define-constant ERR_CONTENT_NOT_ACTIVE (err u407))
(define-constant ERR_ROYALTY_EXCEEDS_100 (err u408))

;; Maximum royalty percentage (100%)
(define-constant MAX_ROYALTY_PERCENTAGE u10000)

;; Data Variables
(define-data-var next-content-id uint u1)
(define-data-var contract-balance uint u0)

;; Data Maps

;; Content registry - stores basic content information
(define-map content-registry
  { content-id: uint }
  {
    creator: principal,
    metadata-uri: (string-utf8 256),
    price: uint,
    created-at: uint,
    is-active: bool,
    total-sales: uint,
    total-revenue: uint
  }
)

;; Royalty configuration for each content
(define-map royalty-config
  { content-id: uint }
  {
    total-royalty-percentage: uint, ;; Out of 10000 (100.00%)
    beneficiaries: (list 10 { address: principal, percentage: uint }),
    last-updated: uint
  }
)

;; Individual earnings tracking
(define-map user-earnings
  { user: principal }
  { total-earned: uint, last-withdrawal: uint }
)

;; Sale records for transparency
(define-map sale-records
  { sale-id: uint }
  {
    content-id: uint,
    buyer: principal,
    amount: uint,
    royalties-distributed: uint,
    timestamp: uint,
    processed: bool
  }
)

(define-data-var next-sale-id uint u1)

;; Content ownership tracking
(define-map content-ownership
  { content-id: uint }
  { owner: principal, transferred-at: uint }
)

;; Private Functions

;; Calculate royalty amount based on percentage
(define-private (calculate-royalty-amount (sale-amount uint) (percentage uint))
  (/ (* sale-amount percentage) MAX_ROYALTY_PERCENTAGE)
)

;; Validate royalty percentages don't exceed 100%
(define-private (validate-royalty-percentages (beneficiaries (list 10 { address: principal, percentage: uint })))
  (let ((total-percentage (fold + (map get-beneficiary-percentage beneficiaries) u0)))
    (<= total-percentage MAX_ROYALTY_PERCENTAGE)
  )
)

;; Helper function to extract percentage from beneficiary tuple
(define-private (get-beneficiary-percentage (beneficiary { address: principal, percentage: uint }))
  (get percentage beneficiary)
)

;; Distribute royalties to a single beneficiary
(define-private (distribute-to-beneficiary 
  (beneficiary { address: principal, percentage: uint })
  (total-royalty-amount uint))
  (let (
    (beneficiary-amount (calculate-royalty-amount total-royalty-amount (get percentage beneficiary)))
    (beneficiary-address (get address beneficiary))
  )
    (if (> beneficiary-amount u0)
      (begin
        ;; Update beneficiary earnings
        (map-set user-earnings
          { user: beneficiary-address }
          {
            total-earned: (+ (default-to u0 (get total-earned (map-get? user-earnings { user: beneficiary-address }))) beneficiary-amount),
            last-withdrawal: (default-to u0 (get last-withdrawal (map-get? user-earnings { user: beneficiary-address })))
          }
        )
        beneficiary-amount
      )
      u0
    )
  )
)

;; Helper function for fold operation
(define-private (distribute-to-single-beneficiary 
  (beneficiary { address: principal, percentage: uint })
  (total-royalty-amount uint))
  (begin
    (distribute-to-beneficiary beneficiary total-royalty-amount)
    total-royalty-amount
  )
)

;; Distribute royalties to all beneficiaries
(define-private (distribute-royalties (content-id uint) (sale-amount uint))
  (match (map-get? royalty-config { content-id: content-id })
    royalty-info
    (let (
      (total-royalty-amount (calculate-royalty-amount sale-amount (get total-royalty-percentage royalty-info)))
      (beneficiaries (get beneficiaries royalty-info))
    )
      (if (> total-royalty-amount u0)
        (begin
          ;; Distribute to each beneficiary - iterate through list
          (fold distribute-to-single-beneficiary beneficiaries total-royalty-amount)
          total-royalty-amount
        )
        u0
      )
    )
    u0
  )
)

;; Public Functions

;; Register new content with royalty configuration
(define-public (register-content 
  (metadata-uri (string-utf8 256))
  (price uint)
  (total-royalty-percentage uint)
  (beneficiaries (list 10 { address: principal, percentage: uint })))
  (let (
    (content-id (var-get next-content-id))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    ;; Validate inputs
    (asserts! (> price u0) ERR_INVALID_AMOUNT)
    (asserts! (<= total-royalty-percentage MAX_ROYALTY_PERCENTAGE) ERR_INVALID_PERCENTAGE)
    (asserts! (> (len beneficiaries) u0) ERR_INVALID_BENEFICIARY)
    (asserts! (validate-royalty-percentages beneficiaries) ERR_ROYALTY_EXCEEDS_100)
    
    ;; Store content information
    (map-set content-registry
      { content-id: content-id }
      {
        creator: tx-sender,
        metadata-uri: metadata-uri,
        price: price,
        created-at: current-time,
        is-active: true,
        total-sales: u0,
        total-revenue: u0
      }
    )
    
    ;; Store royalty configuration
    (map-set royalty-config
      { content-id: content-id }
      {
        total-royalty-percentage: total-royalty-percentage,
        beneficiaries: beneficiaries,
        last-updated: current-time
      }
    )
    
    ;; Set initial ownership
    (map-set content-ownership
      { content-id: content-id }
      { owner: tx-sender, transferred-at: current-time }
    )
    
    ;; Increment next content ID
    (var-set next-content-id (+ content-id u1))
    
    (ok content-id)
  )
)

;; Purchase content and distribute royalties
(define-public (purchase-content (content-id uint) (amount uint))
  (match (map-get? content-registry { content-id: content-id })
    content-info
    (let (
      (content-price (get price content-info))
      (is-active (get is-active content-info))
      (creator (get creator content-info))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
      (sale-id (var-get next-sale-id))
    )
      ;; Validate purchase
      (asserts! is-active ERR_CONTENT_NOT_ACTIVE)
      (asserts! (>= amount content-price) ERR_INVALID_AMOUNT)
      
      ;; Distribute royalties
      (let ((royalties-distributed (distribute-royalties content-id amount)))
        
        ;; Transfer remaining amount to creator
        (let ((creator-amount (- amount royalties-distributed)))
          (if (> creator-amount u0)
            (begin
              ;; Update creator earnings
              (map-set user-earnings
                { user: creator }
                {
                  total-earned: (+ (default-to u0 (get total-earned (map-get? user-earnings { user: creator }))) creator-amount),
                  last-withdrawal: (default-to u0 (get last-withdrawal (map-get? user-earnings { user: creator })))
                }
              )
            )
            true
          )
        )
        
        ;; Update content statistics
        (map-set content-registry
          { content-id: content-id }
          (merge content-info {
            total-sales: (+ (get total-sales content-info) u1),
            total-revenue: (+ (get total-revenue content-info) amount)
          })
        )
        
        ;; Record the sale
        (map-set sale-records
          { sale-id: sale-id }
          {
            content-id: content-id,
            buyer: tx-sender,
            amount: amount,
            royalties-distributed: royalties-distributed,
            timestamp: current-time,
            processed: true
          }
        )
        
        ;; Increment sale ID
        (var-set next-sale-id (+ sale-id u1))
        
        (ok sale-id)
      )
    )
    ERR_NOT_FOUND
  )
)

;; Update royalty configuration (creator only)
(define-public (update-royalty-config 
  (content-id uint)
  (total-royalty-percentage uint)
  (beneficiaries (list 10 { address: principal, percentage: uint })))
  (match (map-get? content-registry { content-id: content-id })
    content-info
    (let (
      (creator (get creator content-info))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
      ;; Verify authorization
      (asserts! (is-eq tx-sender creator) ERR_NOT_AUTHORIZED)
      
      ;; Validate inputs
      (asserts! (<= total-royalty-percentage MAX_ROYALTY_PERCENTAGE) ERR_INVALID_PERCENTAGE)
      (asserts! (> (len beneficiaries) u0) ERR_INVALID_BENEFICIARY)
      (asserts! (validate-royalty-percentages beneficiaries) ERR_ROYALTY_EXCEEDS_100)
      
      ;; Update royalty configuration
      (map-set royalty-config
        { content-id: content-id }
        {
          total-royalty-percentage: total-royalty-percentage,
          beneficiaries: beneficiaries,
          last-updated: current-time
        }
      )
      
      (ok true)
    )
    ERR_NOT_FOUND
  )
)

;; Transfer content ownership
(define-public (transfer-content-ownership (content-id uint) (new-owner principal))
  (match (map-get? content-registry { content-id: content-id })
    content-info
    (let (
      (creator (get creator content-info))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
      ;; Verify authorization
      (asserts! (is-eq tx-sender creator) ERR_NOT_AUTHORIZED)
      
      ;; Update content creator
      (map-set content-registry
        { content-id: content-id }
        (merge content-info { creator: new-owner })
      )
      
      ;; Update ownership tracking
      (map-set content-ownership
        { content-id: content-id }
        { owner: new-owner, transferred-at: current-time }
      )
      
      (ok true)
    )
    ERR_NOT_FOUND
  )
)

;; Withdraw earnings (placeholder - in real implementation would transfer STX)
(define-public (withdraw-earnings)
  (match (map-get? user-earnings { user: tx-sender })
    earnings-info
    (let (
      (total-earned (get total-earned earnings-info))
      (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
      (asserts! (> total-earned u0) ERR_INSUFFICIENT_FUNDS)
      
      ;; Reset earnings and update withdrawal time
      (map-set user-earnings
        { user: tx-sender }
        {
          total-earned: u0,
          last-withdrawal: current-time
        }
      )
      
      (ok total-earned)
    )
    ERR_NOT_FOUND
  )
)

;; Deactivate content (creator only)
(define-public (deactivate-content (content-id uint))
  (match (map-get? content-registry { content-id: content-id })
    content-info
    (begin
      ;; Verify authorization
      (asserts! (is-eq tx-sender (get creator content-info)) ERR_NOT_AUTHORIZED)
      
      ;; Deactivate content
      (map-set content-registry
        { content-id: content-id }
        (merge content-info { is-active: false })
      )
      
      (ok true)
    )
    ERR_NOT_FOUND
  )
)

;; Read-only Functions

;; Get content information
(define-read-only (get-content-info (content-id uint))
  (map-get? content-registry { content-id: content-id })
)

;; Get royalty configuration
(define-read-only (get-royalty-config (content-id uint))
  (map-get? royalty-config { content-id: content-id })
)

;; Get user earnings
(define-read-only (get-user-earnings (user principal))
  (default-to { total-earned: u0, last-withdrawal: u0 } 
    (map-get? user-earnings { user: user }))
)

;; Get sale record
(define-read-only (get-sale-record (sale-id uint))
  (map-get? sale-records { sale-id: sale-id })
)

;; Get content ownership
(define-read-only (get-content-ownership (content-id uint))
  (map-get? content-ownership { content-id: content-id })
)

;; Get next content ID
(define-read-only (get-next-content-id)
  (var-get next-content-id)
)

;; Get next sale ID
(define-read-only (get-next-sale-id)
  (var-get next-sale-id)
)

;; Check if user is content creator
(define-read-only (is-content-creator (content-id uint) (user principal))
  (match (map-get? content-registry { content-id: content-id })
    content-info (is-eq user (get creator content-info))
    false
  )
)

;; Get total earnings for a user
(define-read-only (get-total-earnings (user principal))
  (get total-earned (get-user-earnings user))
)

