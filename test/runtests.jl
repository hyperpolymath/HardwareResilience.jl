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

@testset "monitor_kernel rethrows InterruptException at once" begin
    g = KernelGuardian("interrupt_test"; retry_delay_ms=1)
    calls = Ref(0)
    @test_throws InterruptException monitor_kernel(g, () -> (calls[] += 1; throw(InterruptException())))
    @test calls[] == 1
    @test g.status === :Healthy
    @test isempty(g.failure_log)
end

@testset "thermal zones use the critical trip point" begin
    mktempdir() do root
        function zone(name, temp, trips)
            dir = mkpath(joinpath(root, name))
            write(joinpath(dir, "type"), "cpu\n")
            write(joinpath(dir, "temp"), "$temp\n")
            for (i, (kind, value)) in enumerate(trips)
                write(joinpath(dir, "trip_point_$(i - 1)_type"), "$kind\n")
                write(joinpath(dir, "trip_point_$(i - 1)_temp"), "$value\n")
            end
        end
        zone("thermal_zone0", 58000, [("passive", 60000), ("critical", 100000)])
        zone("thermal_zone1", 95000, [("critical", 100000)])
        zone("thermal_zone2", 95000, [("passive", 60000)])
        mkpath(joinpath(root, "cooling_device0"))

        zones = HardwareResilience._read_thermal_zones(root)
        @test [z.name for z in zones] == ["thermal_zone0", "thermal_zone1", "thermal_zone2"]
        @test [z.temp_celsius for z in zones] == [58.0, 95.0, 95.0]
        @test [z.trip_point_celsius for z in zones] == [100.0, 100.0, nothing]
        @test [z.is_critical for z in zones] == [false, true, false]
    end
end

@testset "EDAC errors are counted by kind" begin
    mktempdir() do root
        @test !HardwareResilience._read_edac(root).present
        for (mc, ce, ue) in [("mc0", 3, 0), ("mc1", 2, 1)]
            dir = mkpath(joinpath(root, mc))
            write(joinpath(dir, "ce_count"), "$ce\n")
            write(joinpath(dir, "ue_count"), "$ue\n")
        end
        ecc = HardwareResilience._read_edac(root)
        @test ecc.present
        @test ecc.error_count == 6
        @test occursin("5 correctable and 1 uncorrectable", ecc.details)
    end
end

@testset "report without thermal zones does not claim OK" begin
    report = ResilienceReport(detect_resilience().timestamp, false, 0, false, :none, "",
                              ThermalZone[], true, false, String[], false, 0, :low, String[])
    text = mktemp() do _, io
        redirect_stdout(() -> print_resilience_report(report), io)
        seekstart(io)
        read(io, String)
    end
    @test occursin(r"Thermal: +No data", text)
end

@testset "exports are correct" begin
        @test isdefined(HardwareResilience, :KernelGuardian)
        @test isdefined(HardwareResilience, :monitor_kernel)
    end

end

include("e2e_test.jl")
include("property_test.jl")
