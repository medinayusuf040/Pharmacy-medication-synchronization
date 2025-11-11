;; title: med-sync-coordinator
;; version: 1.0.0
;; summary: Patient convenience platform for medication synchronization
;; description: Synchronize refill schedules, coordinate medication adjustments, schedule monthly pickups, improve adherence, and reduce trips

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_PATIENT_NOT_FOUND (err u101))
(define-constant ERR_MEDICATION_NOT_FOUND (err u102))
(define-constant ERR_PICKUP_NOT_FOUND (err u103))
(define-constant ERR_ALREADY_ENROLLED (err u104))
(define-constant ERR_INVALID_DATE (err u105))
(define-constant ERR_PICKUP_COMPLETED (err u106))
(define-constant ERR_MEDICATION_EXISTS (err u107))
(define-constant ERR_INVALID_ADHERENCE (err u108))

;; Pickup status codes
(define-constant STATUS_SCHEDULED u1)
(define-constant STATUS_READY u2)
(define-constant STATUS_COMPLETED u3)
(define-constant STATUS_CANCELLED u4)
(define-constant STATUS_MISSED u5)

;; Sync status codes
(define-constant SYNC_PENDING u1)
(define-constant SYNC_ACTIVE u2)
(define-constant SYNC_NEEDS_ADJUSTMENT u3)

;; Data Variables
(define-data-var medication-id-nonce uint u0)
(define-data-var pickup-id-nonce uint u0)
(define-data-var total-patients uint u0)
(define-data-var total-pickups uint u0)
(define-data-var total-medications uint u0)

;; Data Maps

;; Patient profiles
(define-map patients
  { patient-id: principal }
  {
    enrolled-date: uint,
    preferred-pickup-day: uint,
    active-medications: uint,
    total-pickups: uint,
    missed-pickups: uint,
    adherence-score: uint,
    sync-status: uint,
    pharmacy-id: (string-ascii 50),
    is-active: bool
  }
)

;; Medication records
(define-map medications
  { patient-id: principal, med-id: uint }
  {
    medication-name: (string-ascii 100),
    prescription-number: (string-ascii 50),
    original-refill-day: uint,
    synchronized-refill-day: uint,
    days-supply: uint,
    last-pickup-date: uint,
    quantity: uint,
    prescriber: (string-ascii 100),
    is-synchronized: bool,
    is-active: bool
  }
)

;; Pickup appointments
(define-map pickups
  { pickup-id: uint }
  {
    patient-id: principal,
    scheduled-date: uint,
    medications-count: uint,
    status: uint,
    created-at: uint,
    completed-at: (optional uint),
    pharmacy-confirmed: bool,
    notes: (string-ascii 200)
  }
)

;; Adherence tracking
(define-map adherence-records
  { patient-id: principal, record-index: uint }
  {
    pickup-id: uint,
    scheduled-date: uint,
    actual-pickup-date: (optional uint),
    was-on-time: bool,
    days-late: uint
  }
)

;; Synchronization adjustments
(define-map sync-adjustments
  { patient-id: principal, med-id: uint }
  {
    adjustment-date: uint,
    original-day: uint,
    new-day: uint,
    partial-fill-amount: uint,
    reason: (string-ascii 200),
    approved-by: principal
  }
)

;; Medication list per pickup
(define-map pickup-medications
  { pickup-id: uint, med-index: uint }
  { med-id: uint }
)

;; Trip reduction tracking
(define-map trip-savings
  { patient-id: principal }
  {
    estimated-monthly-trips-before: uint,
    actual-monthly-trips-after: uint,
    total-trips-saved: uint,
    time-saved-minutes: uint,
    enrollment-length-months: uint
  }
)

;; Private Functions

;; Check if caller is authorized pharmacy staff
(define-private (is-authorized-pharmacy (caller principal))
  (or (is-eq caller CONTRACT_OWNER) (is-eq caller tx-sender))
)

;; Validate future date
(define-private (is-valid-future-date (date uint))
  (> date stacks-block-height)
)

;; Calculate adherence score (0-100)
(define-private (calculate-adherence-score (completed-pickups uint) (failed-pickups uint))
  (if (is-eq completed-pickups u0)
    u100
    (let ((successful-pickups (- completed-pickups failed-pickups)))
      (/ (* successful-pickups u100) completed-pickups)
    )
  )
)

;; Increment medication ID
(define-private (increment-medication-id)
  (let ((current-id (var-get medication-id-nonce)))
    (var-set medication-id-nonce (+ current-id u1))
    current-id
  )
)

;; Increment pickup ID
(define-private (increment-pickup-id)
  (let ((current-id (var-get pickup-id-nonce)))
    (var-set pickup-id-nonce (+ current-id u1))
    current-id
  )
)

;; Public Functions

;; Enroll patient in medication synchronization program
(define-public (enroll-patient (preferred-pickup-day uint) (pharmacy-id (string-ascii 50)))
  (let ((patient-id tx-sender))
    (asserts! (is-none (map-get? patients { patient-id: patient-id })) ERR_ALREADY_ENROLLED)
    (asserts! (<= preferred-pickup-day u31) ERR_INVALID_DATE)
    
    (map-set patients
      { patient-id: patient-id }
      {
        enrolled-date: stacks-block-height,
        preferred-pickup-day: preferred-pickup-day,
        active-medications: u0,
        total-pickups: u0,
        missed-pickups: u0,
        adherence-score: u100,
        sync-status: SYNC_PENDING,
        pharmacy-id: pharmacy-id,
        is-active: true
      }
    )
    
    (var-set total-patients (+ (var-get total-patients) u1))
    (ok true)
  )
)

;; Add medication to patient's synchronized list
(define-public (add-medication
  (medication-name (string-ascii 100))
  (prescription-number (string-ascii 50))
  (original-refill-day uint)
  (days-supply uint)
  (quantity uint)
  (prescriber (string-ascii 100))
)
  (let (
    (patient-id tx-sender)
    (patient-data (unwrap! (map-get? patients { patient-id: patient-id }) ERR_PATIENT_NOT_FOUND))
    (new-med-id (increment-medication-id))
  )
    (map-set medications
      { patient-id: patient-id, med-id: new-med-id }
      {
        medication-name: medication-name,
        prescription-number: prescription-number,
        original-refill-day: original-refill-day,
        synchronized-refill-day: (get preferred-pickup-day patient-data),
        days-supply: days-supply,
        last-pickup-date: u0,
        quantity: quantity,
        prescriber: prescriber,
        is-synchronized: false,
        is-active: true
      }
    )
    
    (map-set patients
      { patient-id: patient-id }
      (merge patient-data { active-medications: (+ (get active-medications patient-data) u1) })
    )
    
    (var-set total-medications (+ (var-get total-medications) u1))
    (ok new-med-id)
  )
)

;; Update synchronization schedule for a medication
(define-public (update-sync-schedule
  (med-id uint)
  (new-sync-day uint)
  (partial-fill-amount uint)
  (reason (string-ascii 200))
)
  (let (
    (patient-id tx-sender)
    (med-data (unwrap! (map-get? medications { patient-id: patient-id, med-id: med-id }) ERR_MEDICATION_NOT_FOUND))
  )
    (asserts! (<= new-sync-day u31) ERR_INVALID_DATE)
    
    (map-set medications
      { patient-id: patient-id, med-id: med-id }
      (merge med-data { 
        synchronized-refill-day: new-sync-day,
        is-synchronized: true
      })
    )
    
    (map-set sync-adjustments
      { patient-id: patient-id, med-id: med-id }
      {
        adjustment-date: stacks-block-height,
        original-day: (get original-refill-day med-data),
        new-day: new-sync-day,
        partial-fill-amount: partial-fill-amount,
        reason: reason,
        approved-by: tx-sender
      }
    )
    
    (ok true)
  )
)

;; Schedule monthly pickup appointment
(define-public (schedule-pickup (scheduled-date uint) (medications-count uint))
  (let (
    (patient-id tx-sender)
    (patient-data (unwrap! (map-get? patients { patient-id: patient-id }) ERR_PATIENT_NOT_FOUND))
    (new-pickup-id (increment-pickup-id))
  )
    (asserts! (is-valid-future-date scheduled-date) ERR_INVALID_DATE)
    
    (map-set pickups
      { pickup-id: new-pickup-id }
      {
        patient-id: patient-id,
        scheduled-date: scheduled-date,
        medications-count: medications-count,
        status: STATUS_SCHEDULED,
        created-at: stacks-block-height,
        completed-at: none,
        pharmacy-confirmed: false,
        notes: ""
      }
    )
    
    (var-set total-pickups (+ (var-get total-pickups) u1))
    (ok new-pickup-id)
  )
)

;; Confirm pickup completion (pharmacy staff only)
(define-public (confirm-pickup (pickup-id uint) (notes (string-ascii 200)))
  (let ((pickup-data (unwrap! (map-get? pickups { pickup-id: pickup-id }) ERR_PICKUP_NOT_FOUND)))
    (asserts! (is-authorized-pharmacy tx-sender) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq (get status pickup-data) STATUS_COMPLETED)) ERR_PICKUP_COMPLETED)
    
    (let (
      (patient-id (get patient-id pickup-data))
      (patient-data (unwrap! (map-get? patients { patient-id: patient-id }) ERR_PATIENT_NOT_FOUND))
    )
      (map-set pickups
        { pickup-id: pickup-id }
        (merge pickup-data { 
          status: STATUS_COMPLETED,
          completed-at: (some stacks-block-height),
          pharmacy-confirmed: true,
          notes: notes
        })
      )
      
      (map-set patients
        { patient-id: patient-id }
        (merge patient-data { 
          total-pickups: (+ (get total-pickups patient-data) u1),
          adherence-score: (calculate-adherence-score 
            (+ (get total-pickups patient-data) u1)
            (get missed-pickups patient-data)
          )
        })
      )
      
      (ok true)
    )
  )
)

;; Cancel pickup appointment
(define-public (cancel-pickup (pickup-id uint))
  (let ((pickup-data (unwrap! (map-get? pickups { pickup-id: pickup-id }) ERR_PICKUP_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get patient-id pickup-data)) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq (get status pickup-data) STATUS_COMPLETED)) ERR_PICKUP_COMPLETED)
    
    (ok (map-set pickups
      { pickup-id: pickup-id }
      (merge pickup-data { status: STATUS_CANCELLED })
    ))
  )
)

;; Mark pickup as missed and update adherence
(define-public (mark-pickup-missed (pickup-id uint))
  (let (
    (pickup-data (unwrap! (map-get? pickups { pickup-id: pickup-id }) ERR_PICKUP_NOT_FOUND))
    (patient-id (get patient-id pickup-data))
    (patient-data (unwrap! (map-get? patients { patient-id: patient-id }) ERR_PATIENT_NOT_FOUND))
  )
    (asserts! (is-authorized-pharmacy tx-sender) ERR_UNAUTHORIZED)
    
    (map-set pickups
      { pickup-id: pickup-id }
      (merge pickup-data { status: STATUS_MISSED })
    )
    
    (map-set patients
      { patient-id: patient-id }
      (merge patient-data { 
        missed-pickups: (+ (get missed-pickups patient-data) u1),
        adherence-score: (calculate-adherence-score 
          (get total-pickups patient-data)
          (+ (get missed-pickups patient-data) u1)
        )
      })
    )
    
    (ok true)
  )
)

;; Remove medication from synchronization
(define-public (remove-medication (med-id uint))
  (let (
    (patient-id tx-sender)
    (med-data (unwrap! (map-get? medications { patient-id: patient-id, med-id: med-id }) ERR_MEDICATION_NOT_FOUND))
    (patient-data (unwrap! (map-get? patients { patient-id: patient-id }) ERR_PATIENT_NOT_FOUND))
  )
    (map-set medications
      { patient-id: patient-id, med-id: med-id }
      (merge med-data { is-active: false })
    )
    
    (ok (map-set patients
      { patient-id: patient-id }
      (merge patient-data { active-medications: (- (get active-medications patient-data) u1) })
    ))
  )
)

;; Update patient preferences
(define-public (update-patient-preferences (new-pickup-day uint))
  (let (
    (patient-id tx-sender)
    (patient-data (unwrap! (map-get? patients { patient-id: patient-id }) ERR_PATIENT_NOT_FOUND))
  )
    (asserts! (<= new-pickup-day u31) ERR_INVALID_DATE)
    (ok (map-set patients
      { patient-id: patient-id }
      (merge patient-data { preferred-pickup-day: new-pickup-day })
    ))
  )
)

;; Update trip savings data
(define-public (update-trip-savings
  (estimated-before uint)
  (actual-after uint)
  (time-saved-minutes uint)
  (months uint)
)
  (let ((patient-id tx-sender))
    (asserts! (is-some (map-get? patients { patient-id: patient-id })) ERR_PATIENT_NOT_FOUND)
    
    (ok (map-set trip-savings
      { patient-id: patient-id }
      {
        estimated-monthly-trips-before: estimated-before,
        actual-monthly-trips-after: actual-after,
        total-trips-saved: (* (- estimated-before actual-after) months),
        time-saved-minutes: time-saved-minutes,
        enrollment-length-months: months
      }
    ))
  )
)

;; read only functions

;; Get patient profile
(define-read-only (get-patient-profile (patient-id principal))
  (map-get? patients { patient-id: patient-id })
)

;; Get medication details
(define-read-only (get-medication-details (patient-id principal) (med-id uint))
  (map-get? medications { patient-id: patient-id, med-id: med-id })
)

;; Get pickup details
(define-read-only (get-pickup-details (pickup-id uint))
  (map-get? pickups { pickup-id: pickup-id })
)

;; Get adherence statistics
(define-read-only (get-adherence-stats (patient-id principal))
  (match (map-get? patients { patient-id: patient-id })
    patient (ok {
      total-pickups: (get total-pickups patient),
      missed-pickups: (get missed-pickups patient),
      adherence-score: (get adherence-score patient)
    })
    ERR_PATIENT_NOT_FOUND
  )
)

;; Get synchronization adjustment
(define-read-only (get-sync-adjustment (patient-id principal) (med-id uint))
  (map-get? sync-adjustments { patient-id: patient-id, med-id: med-id })
)

;; Get trip savings
(define-read-only (get-trip-savings (patient-id principal))
  (map-get? trip-savings { patient-id: patient-id })
)

;; Get total patients
(define-read-only (get-total-patients)
  (ok (var-get total-patients))
)

;; Get total medications
(define-read-only (get-total-medications)
  (ok (var-get total-medications))
)

;; Get total pickups
(define-read-only (get-total-pickups)
  (ok (var-get total-pickups))
)

;; Check if patient is enrolled
(define-read-only (is-patient-enrolled (patient-id principal))
  (ok (is-some (map-get? patients { patient-id: patient-id })))
)

