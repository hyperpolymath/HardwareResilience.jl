# SPDX-License-Identifier: MPL-2.0
# (MPL-2.0 preferred; MPL-2.0 required for Julia ecosystem)
using Test

using HardwareResilience

@testset "HardwareResilience.jl" begin

    @testset "KernelGuardian construction" begin
        g = KernelGuardian("test_guardian", :Healthy)
        @test g.name == "test_guardian"
        @test g.status === :Healthy
    end

    @testset "KernelGuardian is mutable" begin
        g = KernelGuardian("mut_test", :Healthy)
        @test ismutable(g)
        g.status = :Degraded
        @test g.status === :Degraded
        g.name = "renamed"
        @test g.name == "renamed"
    end

    @testset "KernelGuardian various status values" begin
        for status in [:Healthy, :Degraded, :Failed, :Recovering, :Unknown]
            g = KernelGuardian("status_test", status)
            @test g.status === status
        end
    end

    @testset "KernelGuardian keyword and positional forms agree" begin
        g = KernelGuardian("default_test")
        @test g.status === :Healthy
        @test g.max_retries == 3
        @test g.retry_delay_ms == 100
        @test isempty(g.failure_log)

        g = KernelGuardian("kw_test"; status=:Recovering, max_retries=5, retry_delay_ms=7)
        @test g.status === :Recovering
        @test g.max_retries == 5
        @test g.retry_delay_ms == 7

        g = KernelGuardian("pos_kw_test", :Unknown; max_retries=2, retry_delay_ms=1)
        @test g.status === :Unknown
        @test g.max_retries == 2
        @test g.retry_delay_ms == 1
    end

    @testset "monitor_kernel status transitions use the guardian vocabulary" begin
        g = KernelGuardian("transition_test", :Healthy; retry_delay_ms=1)
        result = @test_logs (:warn, r"exhausted retries") monitor_kernel(g, () -> error("fault"))
        @test result === nothing
        @test g.status === :Degraded
        @test length(g.failure_log) == g.max_retries
        @test monitor_kernel(g, () -> :recovered) === :recovered
        @test g.status === :Healthy
    end

    @testset "monitor_kernel returns op result on success" begin
        g = KernelGuardian("monitor_test", :Healthy)
        result = monitor_kernel(g, () -> 42)
        @test result == 42
    end

    @testset "monitor_kernel returns string from op" begin
        g = KernelGuardian("string_test", :Healthy)
        result = monitor_kernel(g, () -> "hello")
        @test result == "hello"
    end

    @testset "monitor_kernel returns nothing on error" begin
        g = KernelGuardian("error_test", :Healthy)
        result = monitor_kernel(g, () -> error("simulated failure"))
        @test result === nothing
    end

    @testset "monitor_kernel catches DomainError" begin
        g = KernelGuardian("domain_test", :Healthy)
        result = monitor_kernel(g, () -> throw(DomainError(-1, "negative")))
        @test result === nothing
    end

    @testset "monitor_kernel catches BoundsError" begin
        g = KernelGuardian("bounds_test", :Healthy)
        result = monitor_kernel(g, () -> [1, 2, 3][10])
        @test result === nothing
    end

    @testset "monitor_kernel with complex return type" begin
        g = KernelGuardian("complex_test", :Healthy)
        result = monitor_kernel(g, () -> Dict("a" => 1, "b" => 2))
        @test result isa Dict
        @test result["a"] == 1
    end

    @testset "monitor_kernel with no-op" begin
        g = KernelGuardian("noop_test", :Healthy)
        result = monitor_kernel(g, () -> nothing)
        @test result === nothing
    end

    @testset "hardware checks return consistent results on any host" begin
        ecc = check_ecc_memory()
        @test ecc.present isa Bool
        @test ecc.error_count >= 0

        raid = check_raid_status()
        @test raid.status in (:optimal, :degraded, :rebuilding, :none)
        @test raid.present == (raid.status !== :none)

        @test check_thermal_zones() isa Vector{ThermalZone}

        watchdog = check_watchdog_timers()
        @test watchdog.present == !isempty(watchdog.devices)

        power = check_redundant_power()
        @test power.redundant == (power.psu_count >= 2)
    end

    @testset "detect_resilience and print_resilience_report" begin
        report = detect_resilience()
        @test report isa ResilienceReport
        @test report.overall_resilience in (:high, :medium, :low)
        @test !isempty(report.findings)

        text = mktemp() do _, io
            redirect_stdout(() -> print_resilience_report(report), io)
            seekstart(io)
            read(io, String)
        end
        @test occursin("Hardware Resilience Report", text)
        @test all(f -> occursin(f, text), report.findings)
    end

    @testset "exports are correct" begin
        @test isdefined(HardwareResilience, :KernelGuardian)
        @test isdefined(HardwareResilience, :monitor_kernel)
    end

end

include("e2e_test.jl")
include("property_test.jl")
