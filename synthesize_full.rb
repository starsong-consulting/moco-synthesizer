#!/usr/bin/env ruby
# frozen_string_literal: true

# MOCO Full Synthesizer - Creates a complete, plausible company structure
#
# Generates:
# - Users (employees + freelancers) with employments
# - Companies (customers) with contacts
# - Deals/Leads at different stages
# - Offers with line items, linked to deals
# - Projects from accepted offers with team assignments
# - Time tracking (activities) on projects
# - Project expenses
# - Invoices (from projects and offers)
# - Purchases (supplier invoices)
# - CAMT.053 bank statements for payment reconciliation
#
# Usage:
#   ruby synthesize_full.rb [options]
#
# Options:
#   --dry-run     Show what would be created without making API calls
#   --only STEP   Run only specific step (users, companies, deals, offers, projects, etc.)
#   --clean       Archive/delete existing data first
#   --scale SIZE  small (default), medium, large

require "bundler/setup"
require "moco"
require "dotenv/load"
require "faker"
require "optparse"
require "builder"
require "securerandom"
require "ostruct"

Faker::Config.locale = "de"

class MOCOSynthesizer
  # Scale configurations
  SCALES = {
    small: {
      employees: 6,
      freelancers: 2,
      companies: 10,
      contacts_per_company: 1..3,
      deals: 15,
      offers: 12,
      projects: 8,
      activities_per_project: 15..40,
      expenses_per_project: 2..5,
      purchases: 8,
      invoices_extra: 5
    },
    medium: {
      employees: 12,
      freelancers: 4,
      companies: 25,
      contacts_per_company: 2..4,
      deals: 35,
      offers: 25,
      projects: 18,
      activities_per_project: 30..80,
      expenses_per_project: 3..8,
      purchases: 20,
      invoices_extra: 12
    },
    large: {
      employees: 25,
      freelancers: 8,
      companies: 50,
      contacts_per_company: 2..6,
      deals: 70,
      offers: 50,
      projects: 40,
      activities_per_project: 50..150,
      expenses_per_project: 5..12,
      purchases: 40,
      invoices_extra: 25
    }
  }.freeze

  DEAL_STAGES = [
    { name: "Kontaktieren", probability: 10 },
    { name: "Qualifizieren", probability: 20 },
    { name: "Angebot erstellen", probability: 30 },
    { name: "Angebot versendet", probability: 50 },
    { name: "Verhandlungen", probability: 70 },
    { name: "Mündliche Zusage", probability: 90 }
  ].freeze

  EXPENSE_CATEGORIES = [
    "Reisekosten", "Software-Lizenzen", "Hardware", "Büromaterial",
    "Hosting", "Externe Dienstleistung", "Schulung", "Fachliteratur"
  ].freeze

  TASK_TEMPLATES = [
    { name: "Konzeption", rate: 130, billable: true },
    { name: "Entwicklung", rate: 120, billable: true },
    { name: "Design", rate: 110, billable: true },
    { name: "Projektleitung", rate: 140, billable: true },
    { name: "Testing & QA", rate: 100, billable: true },
    { name: "Support", rate: 90, billable: true }
  ].freeze

  ACTIVITY_DESCRIPTIONS = [
    "Feature-Entwicklung", "Bug-Fixing", "Code Review", "Testing",
    "Konzeptarbeit", "Kundenabstimmung", "Dokumentation", "Deployment",
    "Performance-Optimierung", "Refactoring", "API-Integration", "UI-Anpassungen"
  ].freeze

  def initialize(options = {})
    @dry_run = options[:dry_run] || false
    @scale = SCALES[options[:scale] || :small]
    @only = options[:only]

    @moco = MOCO::Client.new(
      subdomain: ENV.fetch("MOCO_SUBDOMAIN"),
      api_key: ENV.fetch("MOCO_API_KEY")
    )

    # Track created entities
    @users = []
    @companies = []
    @contacts = []
    @deals = []
    @deal_categories = []
    @offers = []
    @projects = []
    @invoices = []
    @purchases = []
  end

  def run
    steps = %w[users companies contacts deal_categories deals offers projects activities expenses invoices purchases camt]

    if @only
      steps = [@only] if steps.include?(@only)
    end

    steps.each do |step|
      puts "\n#{"=" * 60}"
      puts "STEP: #{step.upcase}"
      puts "=" * 60
      send("create_#{step}")
    end

    print_summary
  end

  private

  # ============================================================
  # USERS & EMPLOYMENTS
  # ============================================================

  def create_users
    existing = @moco.users.all
    if existing.length >= @scale[:employees] + @scale[:freelancers]
      puts "Using #{existing.length} existing users"
      @users = existing.select(&:active)
      ensure_employments
      return
    end

    puts "Creating #{@scale[:employees]} employees and #{@scale[:freelancers]} freelancers..."

    roles = %w[Entwickler Designer Projektleiter Berater]

    @scale[:employees].times do |i|
      user = create_user(
        firstname: Faker::Name.first_name,
        lastname: Faker::Name.last_name,
        email: "mitarbeiter#{i + 1}@#{ENV["MOCO_SUBDOMAIN"]}.test",
        unit_id: nil,
        active: true,
        external: false
      )
      @users << user if user
    end

    @scale[:freelancers].times do |i|
      user = create_user(
        firstname: Faker::Name.first_name,
        lastname: Faker::Name.last_name,
        email: "freelancer#{i + 1}@#{ENV["MOCO_SUBDOMAIN"]}.test",
        unit_id: nil,
        active: true,
        external: true
      )
      @users << user if user
    end

    ensure_employments
  end

  def create_user(attrs)
    return mock_entity(:user, attrs) if @dry_run

    @moco.users.create(**attrs)
  rescue => e
    puts "  Warning: Could not create user #{attrs[:email]}: #{e.message}"
    nil
  end

  def ensure_employments
    puts "Ensuring all users have employments..."

    @users.each do |user|
      next if @dry_run

      existing = @moco.employments.all.select { |e| e.user&.id == user.id }
      next if existing.any?

      @moco.employments.create(
        user_id: user.id,
        from: (Date.today - 365).to_s,
        pattern: { am: [4, 4, 4, 4, 4], pm: [4, 4, 4, 4, user.external ? 0 : 4] }
      )
      puts "  Created employment for #{user.firstname} #{user.lastname}"
      sleep 0.2
    rescue => e
      puts "  Warning: Could not create employment for #{user.id}: #{e.message}"
    end
  end

  # ============================================================
  # COMPANIES & CONTACTS
  # ============================================================

  def create_companies
    existing = @moco.companies.all.select { |c| c.type == "customer" }
    if existing.length >= @scale[:companies]
      puts "Using #{existing.length} existing companies"
      @companies = existing
      return
    end

    puts "Creating #{@scale[:companies]} customer companies..."

    company_types = ["GmbH", "AG", "KG", "UG", "e.K.", "GbR"]
    industries = ["IT", "Marketing", "Handel", "Produktion", "Beratung", "Medien"]

    @scale[:companies].times do |i|
      name = "#{Faker::Company.name} #{company_types.sample}"

      company = create_company(
        name: name,
        type: "customer",
        website: "https://#{Faker::Internet.domain_name}",
        email: Faker::Internet.email(domain: Faker::Internet.domain_name),
        phone: Faker::PhoneNumber.phone_number,
        address: "#{Faker::Address.street_address}\n#{Faker::Address.zip_code} #{Faker::Address.city}",
        country_code: "DE",
        info: "Branche: #{industries.sample}",
        tags: [industries.sample]
      )
      @companies << company if company
    end
  end

  def create_company(attrs)
    return mock_entity(:company, attrs) if @dry_run

    @moco.companies.create(**attrs)
  rescue => e
    puts "  Warning: Could not create company #{attrs[:name]}: #{e.message}"
    nil
  end

  def create_contacts
    puts "Creating contacts for companies..."

    @companies.each do |company|
      next unless company

      count = rand(@scale[:contacts_per_company])
      count.times do
        contact = create_contact(
          company_id: company.id,
          firstname: Faker::Name.first_name,
          lastname: Faker::Name.last_name,
          gender: %w[M F].sample,
          email: Faker::Internet.email,
          phone: Faker::PhoneNumber.phone_number,
          job_position: ["Geschäftsführer", "Projektleiter", "IT-Leiter", "Einkäufer", "Teamleiter"].sample
        )
        @contacts << contact if contact
      end
    end
  end

  def create_contact(attrs)
    return mock_entity(:contact, attrs) if @dry_run

    @moco.contacts.create(**attrs)
  rescue => e
    puts "  Warning: Could not create contact: #{e.message}"
    nil
  end

  # ============================================================
  # DEAL CATEGORIES & DEALS
  # ============================================================

  def create_deal_categories
    existing = @moco.deal_categories.all
    if existing.any?
      puts "Using #{existing.length} existing deal categories"
      @deal_categories = existing
      return
    end

    puts "Creating deal categories (pipeline stages)..."

    DEAL_STAGES.each do |stage|
      cat = create_deal_category(
        name: stage[:name],
        probability: stage[:probability]
      )
      @deal_categories << cat if cat
    end
  end

  def create_deal_category(attrs)
    return mock_entity(:deal_category, attrs) if @dry_run

    @moco.deal_categories.create(**attrs)
  rescue => e
    puts "  Warning: Could not create deal category: #{e.message}"
    nil
  end

  def create_deals
    existing = @moco.deals.all
    if existing.length >= @scale[:deals]
      puts "Using #{existing.length} existing deals"
      @deals = existing
      return
    end

    puts "Creating #{@scale[:deals]} deals..."

    project_types = [
      "Website Relaunch", "App Entwicklung", "E-Commerce Plattform",
      "CRM Integration", "Cloud Migration", "Prozessautomatisierung",
      "Datenanalyse", "Beratung Digitalisierung"
    ]

    @scale[:deals].times do |i|
      company = @companies.sample
      next unless company

      category = @deal_categories.sample
      user = @users.reject(&:external).sample

      # Distribute status: 30% won, 20% lost, 50% pending
      status = weighted_sample({ pending: 50, won: 30, lost: 20 })

      money = rand(5000..80000)

      deal = create_deal(
        name: "#{project_types.sample} für #{company.name.split.first}",
        company_id: company.id,
        category_id: category&.id,
        user_id: user&.id,
        money: money,
        currency: "EUR",
        status: status,
        info: Faker::Lorem.paragraph(sentence_count: 2)
      )
      @deals << deal if deal
    end
  end

  def create_deal(attrs)
    return mock_entity(:deal, attrs) if @dry_run

    @moco.deals.create(**attrs)
  rescue => e
    puts "  Warning: Could not create deal: #{e.message}"
    nil
  end

  # ============================================================
  # OFFERS
  # ============================================================

  def create_offers
    won_deals = @deals.select { |d| d&.status == "won" }
    pending_deals = @deals.select { |d| d&.status == "pending" }

    puts "Creating offers for won and pending deals..."

    # Create offers for all won deals
    won_deals.each do |deal|
      offer = create_offer_for_deal(deal, status: "accepted")
      @offers << offer if offer
    end

    # Create some offers for pending deals
    pending_deals.sample([@scale[:offers] - won_deals.length, 0].max).each_with_index do |deal, i|
      # Vary status: some sent, some created
      status = i < 3 ? "sent" : "created"
      offer = create_offer_for_deal(deal, status: status)
      @offers << offer if offer
    end

    # Create one rejected offer
    if pending_deals.any?
      deal = pending_deals.last
      offer = create_offer_for_deal(deal, status: "archived")
      @offers << offer if offer
    end
  end

  def create_offer_for_deal(deal, status:)
    return mock_entity(:offer, { deal_id: deal.id, status: status }) if @dry_run

    company = @moco.companies.find(deal.company.id) rescue nil
    days_ago = rand(7..60)
    offer_date = Date.today - days_ago

    # Calculate hours based on deal value
    total_hours = (deal.money / 120.0).round

    items = [
      { type: "title", title: "Projektangebot" },
      { type: "item", title: "Konzeption & Planung", quantity: (total_hours * 0.2).round, unit: "h", unit_price: 130 },
      { type: "item", title: "Entwicklung", quantity: (total_hours * 0.5).round, unit: "h", unit_price: 120 },
      { type: "item", title: "Testing & QA", quantity: (total_hours * 0.15).round, unit: "h", unit_price: 100 },
      { type: "item", title: "Projektmanagement", quantity: (total_hours * 0.15).round, unit: "h", unit_price: 140 }
    ]

    offer = @moco.offers.create(
      deal_id: deal.id,
      recipient_address: "#{company&.name}\n#{company&.address || "Musterstraße 1\n12345 Berlin"}",
      date: offer_date.to_s,
      due_date: (offer_date + 30).to_s,
      title: "Angebot: #{deal.name}",
      tax: 19.0,
      currency: "EUR",
      items: items
    )

    # Update status if not "created"
    if status != "created" && offer
      @moco.offers.update_status(offer.id, status: status)
    end

    puts "  Created offer #{offer.identifier}: €#{offer.net_total} (#{status})"
    sleep 0.3
    offer
  rescue => e
    puts "  Warning: Could not create offer for deal #{deal.id}: #{e.message}"
    nil
  end

  # ============================================================
  # PROJECTS (from accepted offers)
  # ============================================================

  def create_projects
    accepted_offers = @offers.select { |o| o&.status == "accepted" }

    puts "Creating projects from #{accepted_offers.length} accepted offers..."

    accepted_offers.each do |offer|
      project = create_project_from_offer(offer)
      @projects << project if project
    end

    # Also create some internal/overhead projects
    create_internal_projects
  end

  def create_project_from_offer(offer)
    return mock_entity(:project, { offer_id: offer.id }) if @dry_run

    full_offer = @moco.offers.find(offer.id)
    deal = @moco.deals.find(full_offer.deal.id)
    company = @moco.companies.find(deal.company.id) rescue @companies.sample
    leader = @users.reject(&:external).sample

    project = @moco.projects.create(
      name: deal.name,
      currency: "EUR",
      leader_id: leader.id,
      customer_id: company.id,
      deal_id: deal.id,
      billing_variant: "task",
      billing_address: full_offer.recipient_address,
      tags: ["Kundenprojekt"]
    )

    # Link offer to project
    @moco.offers.assign(offer.id, project_id: project.id, company_id: company.id)

    # Create tasks
    create_project_tasks(project)

    # Assign team members
    assign_project_team(project)

    puts "  Created project: #{project.name}"
    sleep 0.3
    project
  rescue => e
    puts "  Warning: Could not create project from offer #{offer.id}: #{e.message}"
    nil
  end

  def create_internal_projects
    return if @dry_run

    internal_projects = ["Intern", "Akquise", "Weiterbildung"]
    own_company = @moco.companies.all.find { |c| c.type == "organization" }

    internal_projects.each do |name|
      existing = @moco.projects.all.find { |p| p.name == name }
      next if existing

      leader = @users.reject(&:external).sample

      project = @moco.projects.create(
        name: name,
        currency: "EUR",
        leader_id: leader.id,
        customer_id: own_company&.id || @companies.first&.id,
        billing_variant: "project",
        billable: false,
        tags: ["Intern"]
      )

      create_project_tasks(project, internal: true)
      assign_project_team(project, all_users: true)

      @projects << project
      puts "  Created internal project: #{name}"
    rescue => e
      puts "  Warning: Could not create internal project #{name}: #{e.message}"
    end
  end

  def create_project_tasks(project, internal: false)
    tasks = internal ?
      [{ name: "Allgemein", rate: 0, billable: false }] :
      TASK_TEMPLATES

    tasks.each do |task|
      project.tasks.create(
        name: task[:name],
        hourly_rate: task[:rate],
        billable: task[:billable]
      )
      sleep 0.1
    rescue => e
      # Task might already exist
    end
  end

  def assign_project_team(project, all_users: false)
    team = all_users ? @users : @users.sample(rand(2..5))

    team.each do |user|
      project.contracts.create(
        user_id: user.id,
        billable: true,
        active: true,
        hourly_rate: user.external ? 80 : [100, 110, 120, 130].sample
      )
      sleep 0.1
    rescue => e
      # User might already be assigned
    end
  end

  # ============================================================
  # ACTIVITIES (Time Tracking)
  # ============================================================

  def create_activities
    puts "Creating time entries for projects..."

    @projects.each do |project|
      next unless project
      create_activities_for_project(project)
    end
  end

  def create_activities_for_project(project)
    return if @dry_run

    full_project = @moco.projects.find(project.id)
    tasks = full_project.tasks.all
    contracts = full_project.contracts.all

    return if tasks.empty? || contracts.empty?

    # Determine activity count based on project type
    is_internal = full_project.tags&.include?("Intern")
    count = is_internal ?
      rand(30..60) :
      rand(@scale[:activities_per_project])

    # Spread activities over the last 3-6 months
    start_date = Date.today - rand(90..180)

    count.times do
      activity_date = start_date + rand(0..(Date.today - start_date).to_i)
      next if activity_date > Date.today

      task = tasks.sample
      contract = contracts.sample
      hours = [0.5, 1, 1.5, 2, 3, 4, 5, 6, 8].sample

      @moco.activities.create(
        date: activity_date.to_s,
        project_id: project.id,
        task_id: task.id,
        user_id: contract.user_id,
        hours: hours,
        description: ACTIVITY_DESCRIPTIONS.sample
      )
      sleep 0.15
    rescue => e
      # Skip failed activities
    end

    logged = @moco.activities.all.select { |a| a.project&.id == project.id }.sum { |a| a.hours.to_f }
    puts "  #{project.name}: #{logged.round(1)}h logged"
  end

  # ============================================================
  # PROJECT EXPENSES
  # ============================================================

  def create_expenses
    puts "Creating project expenses..."

    @projects.reject { |p| p&.tags&.include?("Intern") }.each do |project|
      next unless project
      create_expenses_for_project(project)
    end
  end

  def create_expenses_for_project(project)
    return if @dry_run

    count = rand(@scale[:expenses_per_project])

    count.times do
      unit_price = [50, 100, 150, 200, 500, 1000].sample
      quantity = rand(1..5)

      project.expenses.create(
        date: (Date.today - rand(30..120)).to_s,
        title: EXPENSE_CATEGORIES.sample,
        quantity: quantity,
        unit: ["Stück", "Lizenz", "Monat", "Stunden"].sample,
        unit_price: unit_price,
        unit_cost: (unit_price * 0.7).round(2),
        billable: [true, true, false].sample,
        budget_relevant: true
      )
      sleep 0.15
    rescue => e
      # Skip failed expenses
    end
  end

  # ============================================================
  # INVOICES
  # ============================================================

  def create_invoices
    puts "Creating invoices..."

    # Create invoices for projects with activities
    @projects.reject { |p| p&.tags&.include?("Intern") }.each do |project|
      next unless project
      create_invoice_for_project(project)
    end

    # Update offer statuses for invoiced projects
    update_offer_statuses
  end

  def create_invoice_for_project(project)
    return if @dry_run

    full_project = @moco.projects.find(project.id)
    activities = @moco.activities.all.select { |a| a.project&.id == project.id }
    total_hours = activities.sum { |a| a.hours.to_f }

    return if total_hours < 10  # Skip projects with little activity

    # Create invoice for ~60-80% of logged hours
    invoice_hours = (total_hours * rand(0.6..0.8)).round
    rate = 120

    company = full_project.customer

    invoice = @moco.invoices.create(
      customer_id: company.id,
      project_id: project.id,
      recipient_address: "#{company.name}\n#{Faker::Address.street_address}\n#{Faker::Address.zip_code} #{Faker::Address.city}",
      date: (Date.today - rand(7..45)).to_s,
      due_date: (Date.today + rand(14..30)).to_s,
      title: "Rechnung: #{project.name}",
      tax: 19.0,
      currency: "EUR",
      items: [
        { type: "item", title: "Leistungen gemäß Projekt", quantity: invoice_hours, unit: "h", unit_price: rate }
      ]
    )

    # Set some invoices as sent or paid
    status = weighted_sample({ created: 20, sent: 40, paid: 40 })
    if status == "sent"
      @moco.invoices.update_status(invoice.id, status: "sent")
    elsif status == "paid"
      @moco.invoices.update_status(invoice.id, status: "sent")
      # Payment will be created via CAMT import
    end

    @invoices << invoice
    puts "  Invoice #{invoice.identifier}: €#{invoice.net_total} (#{status})"
    sleep 0.3
  rescue => e
    puts "  Warning: Could not create invoice for project #{project.id}: #{e.message}"
  end

  def update_offer_statuses
    return if @dry_run

    @offers.select { |o| o&.status == "accepted" }.each do |offer|
      full_offer = @moco.offers.find(offer.id)
      next unless full_offer.project

      # Check if project has invoices
      project_invoices = @invoices.select { |i| i&.project&.id == full_offer.project.id }

      if project_invoices.any?
        total_invoiced = project_invoices.sum { |i| i.net_total.to_f }
        if total_invoiced >= full_offer.net_total * 0.9
          @moco.offers.update_status(offer.id, status: "billed")
        else
          @moco.offers.update_status(offer.id, status: "partially_billed")
        end
      end
    rescue => e
      # Skip
    end
  end

  # ============================================================
  # PURCHASES (Supplier Invoices)
  # ============================================================

  def create_purchases
    puts "Creating #{@scale[:purchases]} purchases (supplier invoices)..."

    suppliers = [
      "AWS Deutschland GmbH", "Google Cloud", "Microsoft Azure",
      "Hetzner Online GmbH", "Adobe Inc.", "JetBrains s.r.o.",
      "GitHub Inc.", "Atlassian Pty Ltd", "Slack Technologies"
    ]

    @scale[:purchases].times do
      purchase = create_purchase(suppliers.sample)
      @purchases << purchase if purchase
    end
  end

  def create_purchase(supplier)
    return mock_entity(:purchase, { supplier: supplier }) if @dry_run

    amount = [99, 199, 499, 999, 1499, 2999].sample
    purchase_date = Date.today - rand(14..90)

    purchase = @moco.purchases.create(
      date: purchase_date.to_s,
      due_date: (purchase_date + 30).to_s,
      title: "#{supplier} - #{["Lizenz", "Hosting", "Service", "Subscription"].sample}",
      net_total: amount,
      tax: 19.0,
      currency: "EUR",
      payment_method: "bank_transfer"
    )

    # Set some as pending, some as paid
    status = weighted_sample({ pending: 40, approved: 30, paid: 30 })
    if status != "pending"
      @moco.purchases.update_status(purchase.id, status: status)
    end

    puts "  Purchase: #{purchase.title} - €#{amount}"
    sleep 0.3
    purchase
  rescue => e
    puts "  Warning: Could not create purchase: #{e.message}"
    nil
  end

  # ============================================================
  # CAMT.053 Bank Statements
  # ============================================================

  def create_camt
    puts "Generating CAMT.053 bank statements..."

    generate_incoming_camt
    generate_outgoing_camt
  end

  def generate_incoming_camt
    # Get sent/paid invoices for incoming payments
    payable_invoices = @invoices.select do |inv|
      next false unless inv
      status = @moco.invoices.find(inv.id).status rescue nil
      %w[sent paid].include?(status)
    end

    return if payable_invoices.empty?

    xml = build_camt053(
      entries: payable_invoices.map do |inv|
        full_inv = @moco.invoices.find(inv.id) rescue nil
        next nil unless full_inv
        {
          amount: full_inv.gross_total,
          date: Date.parse(full_inv.date.to_s) + rand(14..45),
          reference: full_inv.identifier,
          party_name: full_inv.customer&.name || "Kunde"
        }
      end.compact,
      direction: :credit
    )

    File.write("bank_statement_incoming.xml", xml)
    puts "  Generated: bank_statement_incoming.xml (#{payable_invoices.length} payments)"
  end

  def generate_outgoing_camt
    paid_purchases = @purchases.compact
    return if paid_purchases.empty?

    xml = build_camt053(
      entries: paid_purchases.map do |pur|
        full_pur = @moco.purchases.find(pur.id) rescue nil
        next nil unless full_pur
        {
          amount: full_pur.gross_total,
          date: Date.parse(full_pur.date.to_s) + rand(7..21),
          reference: "PURCHASE-#{full_pur.id}",
          party_name: full_pur.title.split(" - ").first
        }
      end.compact,
      direction: :debit
    )

    File.write("bank_statement_outgoing.xml", xml)
    puts "  Generated: bank_statement_outgoing.xml (#{paid_purchases.length} payments)"
  end

  def build_camt053(entries:, direction:)
    total = entries.sum { |e| e[:amount].to_f }
    opening = direction == :credit ? 50_000 : 200_000
    closing = direction == :credit ? opening + total : opening - total

    xml = Builder::XmlMarkup.new(indent: 2)
    xml.instruct! :xml, version: "1.0", encoding: "UTF-8"

    xml.Document(xmlns: "urn:iso:std:iso:20022:tech:xsd:camt.053.001.08") do
      xml.BkToCstmrStmt do
        xml.GrpHdr do
          xml.MsgId SecureRandom.uuid
          xml.CreDtTm DateTime.now.iso8601
        end

        xml.Stmt do
          xml.Id SecureRandom.uuid
          xml.LglSeqNb 1
          xml.CreDtTm DateTime.now.iso8601
          xml.FrToDt do
            xml.FrDtTm (Date.today - 180).to_datetime.iso8601
            xml.ToDtTm Date.today.to_datetime.iso8601
          end

          # Account info
          xml.Acct do
            xml.Id { xml.IBAN "DE89370400440532013000" }
            xml.Ccy "EUR"
            xml.Ownr { xml.Nm ENV.fetch("MOCO_SUBDOMAIN", "Test GmbH") }
            xml.Svcr { xml.FinInstnId { xml.BICFI "COBADEFFXXX" } }
          end

          # Balances
          xml.Bal do
            xml.Tp { xml.CdOrPrtry { xml.Cd "OPBD" } }
            xml.Amt(opening, Ccy: "EUR")
            xml.CdtDbtInd "CRDT"
            xml.Dt { xml.Dt (Date.today - 180).to_s }
          end

          xml.Bal do
            xml.Tp { xml.CdOrPrtry { xml.Cd "CLBD" } }
            xml.Amt(closing.round(2), Ccy: "EUR")
            xml.CdtDbtInd "CRDT"
            xml.Dt { xml.Dt Date.today.to_s }
          end

          # Summary
          xml.TxsSummry do
            xml.TtlNtries do
              xml.NbOfNtries entries.length
              xml.Sum total.round(2)
              xml.TtlNetNtryAmt total.round(2)
              xml.CdtDbtInd(direction == :credit ? "CRDT" : "DBIT")
            end
          end

          # Entries
          entries.each do |entry|
            build_camt_entry(xml, entry, direction)
          end
        end
      end
    end
  end

  def build_camt_entry(xml, entry, direction)
    payment_date = entry[:date]
    payment_date = Date.today if payment_date > Date.today

    xml.Ntry do
      xml.Amt(entry[:amount].round(2), Ccy: "EUR")
      xml.CdtDbtInd(direction == :credit ? "CRDT" : "DBIT")
      xml.Sts { xml.Cd "BOOK" }
      xml.BookgDt { xml.Dt payment_date.to_s }
      xml.ValDt { xml.Dt payment_date.to_s }
      xml.AcctSvcrRef SecureRandom.uuid

      xml.BkTxCd do
        xml.Domn do
          xml.Cd "PMNT"
          xml.Fmly do
            xml.Cd(direction == :credit ? "RCDT" : "ICDT")
            xml.SubFmlyCd "ESCT"
          end
        end
      end

      xml.NtryDtls do
        xml.TxDtls do
          xml.Refs do
            xml.EndToEndId entry[:reference]
            xml.TxId SecureRandom.uuid
          end
          xml.Amt(entry[:amount].round(2), Ccy: "EUR")
          xml.CdtDbtInd(direction == :credit ? "CRDT" : "DBIT")
          xml.RltdPties do
            if direction == :credit
              xml.Dbtr { xml.Nm entry[:party_name] }
            else
              xml.Cdtr { xml.Nm entry[:party_name] }
            end
          end
          xml.RmtInf { xml.Ustrd "#{entry[:reference]} Zahlung" }
        end
      end
    end
  end

  # ============================================================
  # HELPERS
  # ============================================================

  def weighted_sample(weights)
    total = weights.values.sum
    random = rand(total)

    cumulative = 0
    weights.each do |key, weight|
      cumulative += weight
      return key.to_s if random < cumulative
    end

    weights.keys.first.to_s
  end

  def mock_entity(type, attrs)
    OpenStruct.new(id: rand(1000..9999), **attrs)
  end

  def print_summary
    puts "\n#{"=" * 60}"
    puts "SYNTHESIS COMPLETE"
    puts "=" * 60

    puts "\nCreated:"
    puts "  Users: #{@users.length}"
    puts "  Companies: #{@companies.length}"
    puts "  Contacts: #{@contacts.length}"
    puts "  Deal Categories: #{@deal_categories.length}"
    puts "  Deals: #{@deals.length}"
    puts "  Offers: #{@offers.length}"
    puts "  Projects: #{@projects.length}"
    puts "  Invoices: #{@invoices.length}"
    puts "  Purchases: #{@purchases.length}"

    if File.exist?("bank_statement_incoming.xml")
      puts "\nCAMT Files:"
      puts "  bank_statement_incoming.xml"
      puts "  bank_statement_outgoing.xml"
    end
  end
end

# ============================================================
# MAIN
# ============================================================

if __FILE__ == $PROGRAM_NAME
  options = { scale: :small }

  OptionParser.new do |opts|
    opts.banner = "Usage: #{$PROGRAM_NAME} [options]"

    opts.on("--dry-run", "Show what would be created") do
      options[:dry_run] = true
    end

    opts.on("--only STEP", "Run only specific step") do |step|
      options[:only] = step
    end

    opts.on("--scale SIZE", %i[small medium large], "Scale: small, medium, large") do |scale|
      options[:scale] = scale
    end

    opts.on("-h", "--help", "Show help") do
      puts opts
      exit
    end
  end.parse!

  puts "MOCO Full Synthesizer"
  puts "Scale: #{options[:scale]}"
  puts "Dry run: #{options[:dry_run]}"
  puts

  synthesizer = MOCOSynthesizer.new(options)
  synthesizer.run
end
