# Zephyr 4.1.0 · XIAO nRF52840 Sense

板目标 `xiao_ble/nrf52840/sense`。USB 写入样机 UF2 与连接参数配置不依赖 iOS。使用仓库内工程路径构建，CMake 从 shared/iMicLink.swift 生成头文件。工程应位于完整 iMic checkout 中。

```bash
# 在单独的 Zephyr 工具目录中准备 v4.1.0，依赖组件版本由其 west.yml 固定。
west init -m https://github.com/zephyrproject-rtos/zephyr --mr v4.1.0 zephyr-work
cd zephyr-work
west update
west zephyr-export
python -m pip install -r zephyr/scripts/requirements.txt
# 安装 Zephyr SDK 0.17.x ARM 工具链，或使用 Arm GNU Toolchain 14.2.Rel1。
west build -p always -b xiao_ble/nrf52840/sense /absolute/path/to/iMic/hardware/voxchord-key/firmware
```

本次实际使用 Zephyr v4.1.0 源码、west 清单锁定的 Nordic HAL/CMSIS、Mbed TLS、picolibc 等模块、GNU Arm Embedded 14.2.Rel1 和 Ninja。GNU 工具链设置为 `ZEPHYR_TOOLCHAIN_VARIANT=gnuarmemb` 及 `GNUARMEMB_TOOLCHAIN_PATH=<工具链根目录>`。Mac 的构建根及 Zephyr 根须用一致的物理路径，例如同时使用 /private/tmp。可直接检查 [样机 UF2](artifacts/voxchord-key.uf2) 和 [摘要](artifacts/SHA256SUMS)。

1. 首次安装需能接触模组复位键。USB 数据线连接 XIAO，依 Seeed 官方双击 RESET 进入工厂 UF2 引导盘，将固件 UF2 拷入。外壳合上后复位键位于内部；SWD 可用于装电池前的夹具工序。供电池方式工作时，通过外部 PTT 低电平唤醒。
2. 在本分支 Mac 应用的配对界面显示当前配对码。未配对的语音键插 USB 后唤醒，紫灯等待有线配置；已配对时插 USB 后快速双击 PTT 进入同一模式。使用 `python -m pip install pyserial`，运行 `python provision.py /dev/cu.usbmodem…`，在隐藏输入提示中键入 Mac 当前六位码。成功时绿灯并休眠。90 秒超时后重新唤醒。
3. 在所需输入框内按住 PTT，橙灯表示正在拾音；松手后蓝灯表示处理。绿灯表示完成，红灯表示电量、连接、缓存或服务异常。用 Mac 状态和历史记录查看识别及输入结果。若在结果返回前再次按键，本轮结束后须松开再按。
4. 使用受保护单节电池，台架确认约 50 mA 充电档，3.4 V 低电量拒绝采集，电池保护独立于软件。A 版固件使用 Zephyr 测试用 USB VID/PID；销售产品需取得可用的标识与完成整机测试。

启动和接收在主线程串行处理，PDM 在线程优先级 3 中持续采集。采集 FIFO、高水位溢出、RAM 回收边界和 Mac 输入目标策略见 [系统架构](../docs/ARCHITECTURE.md)。[Seeed 引导与接线](https://wiki.seeedstudio.com/XIAO_BLE/) · [Zephyr 板支持](https://docs.zephyrproject.org/latest/boards/seeed/xiao_ble/doc/index.html)
